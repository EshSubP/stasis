import Foundation
import Testing
import SQLite3
@testable import ProcessKit

private func temporaryHistory(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder.appendingPathComponent("test.sqlite"))
}

private func example(_ memory: UInt64) -> HistorySample {
    HistorySample(scope: .system, key: "mac", name: "This Mac", memory: memory,
                  cpu: nil, pressure: 2, swap: 0, traffic: 10)
}

@Test func reopenAndCompactHistory() throws {
    try temporaryHistory { url in
        let t: Int64 = 900000
        do {
            let store = try HistoryStore(url: url)
            for offset in [0, 15, 60, 75] {
                try store.append([example(UInt64(offset))], at: t + Int64(offset))
            }
            try store.append([example(90)], at: t + 7200)
        }
        let store = try HistoryStore(url: url)
        func points(_ offset: Int64) throws -> [HistoryPoint] {
            try store.series(scope: .system, selection: nil, seconds: 700000, now: t + offset).points
        }
        let minute = try points(7200)
        #expect(minute.map(\.memory) == [15, 75, 90])
        #expect(minute.first?.cpu == nil)
        #expect(minute.first?.swap == 0)
        #expect(minute.first?.traffic == 10)
        try store.append([example(100)], at: t + 90000)
        #expect(try points(90000).map(\.memory) == [75, 90, 100])
        try store.append([example(120)], at: t + 605000)
        #expect(try points(605000).map(\.memory) == [90, 100, 120])
    }
}

@Test func historyKeepsSubjectsSeparateAndMissingValuesUnknown() throws {
    let id = UUID()
    var index = AgentIndex()
    index.add(.init(1, 1), agent: "Codex", project: "/private/a", thread: id, workerOnly: true)
    index.add(.init(1, 1), agent: "server", shared: true)
    let snapshot = Snapshot(projects: [Project(.project("/private/a"), []), Project(.project("/other/a"), [])],
                            pressure: .unknown, used: nil, total: 1000, sessions: index.sessions([:]))
    let rows = HistorySample.collect(snapshot, traffic: nil)
    #expect(rows.count == 4)
    #expect(rows.allSatisfy { !$0.name.contains("/") && !$0.name.contains(id.uuidString.lowercased()) })
    try temporaryHistory { url in
        let store = try HistoryStore(url: url)
        try store.append(rows, at: 100)
        let projects = try store.series(scope: .project, selection: nil, seconds: 900, now: 101)
        #expect(projects.subjects.count == 2)
        #expect(Set(projects.subjects.map(\.name)).count == 2)
        let session = try store.series(scope: .session, selection: nil, seconds: 900, now: 101)
        #expect(session.points.count == 1)
        #expect(session.points.first?.memory == nil)
        #expect(try store.series(scope: .session, selection: nil, seconds: 900, now: 1001).subjects.isEmpty)
    }
}

@Test func growthResetsForReusedPIDsAndSleep() {
    var tracker = GrowthTracker()
    func update(_ time: Int64, _ start: UInt64, _ mb: UInt64) -> [ProcessGrowth] {
        tracker.update([1: Reading(id: .init(1, start), parent: 0, name: "worker", bytes: mb << 20)], at: time)
    }
    for i in 0..<4 { #expect(update(Int64(15 * i), 1, UInt64(i * 5)).isEmpty) }
    #expect(update(60, 1, 25).first?.bytes == 25 << 20)
    #expect(update(75, 2, 100).isEmpty)
    #expect(update(300, 2, 200).isEmpty)
}

@Test func representativeHistoryWriteCost() throws {
    try temporaryHistory { url in
        let store = try HistoryStore(url: url)
        var rows = [example(10_000_000_000)]
        for i in 0..<70 {
            rows.append(HistorySample(scope: .session, key: String(i), name: "Agent \(i)", memory: 301234567, cpu: 1.234))
        }
        let start = Date()
        for i in 0..<240 { try store.append(rows, at: 1800000000 + Int64(i * 15)) }
        let elapsed = Date().timeIntervalSince(start)
        let points = try store.series(scope: .system, selection: nil, seconds: 3600, now: 1800003600).points
        #expect(points.count == 240)
        print("History ms per 71-row batch:", elapsed * 1000 / 240)
    }
}

/// A file as the app wrote it before readings were split into `recent` and `archive`.
private func legacyHistory(_ url: URL, now: Int64) throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    var sql = """
    PRAGMA journal_mode=WAL;
    CREATE TABLE subjects(id INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT, token TEXT, name TEXT, UNIQUE(scope,token));
    CREATE TABLE samples(subject INTEGER, time INTEGER, memory INTEGER, cpu REAL, pressure INTEGER,
      swap INTEGER, traffic REAL, PRIMARY KEY(subject,time)) WITHOUT ROWID;
    INSERT INTO subjects(scope,token,name) VALUES('System','mac','This Mac'),('Projects','a','Alpha'),
      ('Projects','b','Beta'),('Agents','s1','Agent'),('Agents','s2','Agent');
    """
    // Two days at the old store's resolution: 5 min past a day, 1 min past an hour, 15 s within it.
    var time = now - 2 * 86400
    while time <= now {
        let age = now - time
        for subject in 1...5 where subject != 5 || age < 7200 {
            let cpu = subject == 2 ? "NULL" : "\(Double(time % 97) / 4)"
            sql += "INSERT INTO samples VALUES(\(subject),\(time),\(time % 1000 * Int64(subject)),\(cpu),"
                + "\(subject == 1 ? "2" : "NULL"),\(subject == 1 ? "0" : "NULL"),NULL);\n"
        }
        time += age > 86400 ? 300 : age > 3600 ? 60 : 15
    }
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

private func everySeries(_ store: HistoryStore, now: Int64) throws -> [String] {
    var out = [String]()
    for scope in HistoryScope.allCases {
        for seconds: Int64 in [900, 3600, 21600, 86400, 604800] {
            let first = try store.series(scope: scope, selection: nil, seconds: seconds, now: now)
            for selection in [nil] + first.subjects.map(\.id) {
                let series = try store.series(scope: scope, selection: selection, seconds: seconds, now: now)
                out.append("\(scope) \(seconds) \(series.subjects) \(String(describing: series.selected)) "
                    + series.points.map { "\($0.id),\(String(describing: $0.memory)),\(String(describing: $0.cpu)),"
                        + "\(String(describing: $0.pressure)),\(String(describing: $0.swap)),\(String(describing: $0.traffic))" }
                    .joined(separator: ";"))
            }
        }
    }
    return out
}

private func objects(_ url: URL) -> [String] {
    var db: OpaquePointer?
    sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(db) }
    var query: OpaquePointer?
    sqlite3_prepare_v2(db, "SELECT type||' '||name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name", -1, &query, nil)
    defer { sqlite3_finalize(query) }
    var names = [String]()
    while sqlite3_step(query) == SQLITE_ROW { names.append(String(cString: sqlite3_column_text(query, 0))) }
    return names
}

@Test func historyUpgradeKeepsEverySeries() throws {
    try temporaryHistory { url in
        let now: Int64 = 1_800_000_000
        try legacyHistory(url, now: now)
        // A reader built for the new layout still reads a file the app hasn't upgraded yet.
        let before = try everySeries(HistoryStore(reading: url), now: now)
        #expect(before.count > 20)
        #expect(before.contains { $0.contains("· #") })
        do {
            let store = try HistoryStore(url: url)
            #expect(try everySeries(store, now: now) == before)
        }
        #expect(objects(url) == ["table archive", "table meta", "table recent", "view samples",
                                 "trigger samples_delete", "trigger samples_insert", "table subjects"])
        // Upgrading again changes nothing, and read-only readers see the same.
        #expect(try everySeries(HistoryStore(url: url), now: now) == before)
        #expect(try everySeries(HistoryStore(reading: url), now: now) == before)
    }
}

@Test func failedHistoryUpgradeKeepsTheOldTable() throws {
    try temporaryHistory { url in
        try legacyHistory(url, now: 1_800_000_000)
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        // A stray `archive` table makes the rename fail halfway through the upgrade.
        sqlite3_exec(db, "CREATE TABLE archive(x)", nil, nil, nil)
        sqlite3_close(db)
        let before = try everySeries(HistoryStore(reading: url), now: 1_800_000_000)
        #expect(throws: (any Error).self) { try HistoryStore(url: url) }
        #expect(objects(url) == ["table archive", "table samples", "table subjects"])
        #expect(try everySeries(HistoryStore(reading: url), now: 1_800_000_000) == before)
    }
}

@Test func historyRecordsInRecentAndArchivesHourly() throws {
    try temporaryHistory { url in
        let t: Int64 = 900_000
        do {
            let store = try HistoryStore(url: url)
            for offset in stride(from: 0, through: 3585, by: 15) {
                try store.append([example(UInt64(offset))], at: t + Int64(offset))
            }
        }
        func count(_ sql: String) -> Int64 {
            var db: OpaquePointer?
            sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
            defer { sqlite3_close(db) }
            var query: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &query, nil)
            defer { sqlite3_finalize(query) }
            return sqlite3_step(query) == SQLITE_ROW ? sqlite3_column_int64(query, 0) : -1
        }
        #expect(count("SELECT count(*) FROM recent") == 240)
        #expect(count("SELECT count(*) FROM archive") == 0)
        // The last upkeep time survives a relaunch, so reopening doesn't redo it.
        #expect(count("SELECT value FROM meta WHERE key='maintained'") == t)
        let store = try HistoryStore(url: url)
        try store.append([example(3600)], at: t + 3600)
        // The upkeep an hour later moved nothing past the one-hour mark yet...
        #expect(count("SELECT count(*) FROM archive") == 0)
        try store.append([example(7260)], at: t + 7260)
        // ...and an hour after that it moved the first hour, one reading a minute, out of `recent`.
        #expect(count("SELECT count(*) FROM archive") == 61)
        #expect(count("SELECT count(*) FROM recent") == 1)
        #expect(count("SELECT count(*) FROM samples") == 62)
        let points = try store.series(scope: .system, selection: nil, seconds: 86400, now: t + 7260).points
        #expect(points.map(\.id) == (0..<60).map { t + 45 + 60 * $0 } + [t + 3600, t + 7260])
    }
}

@Test func anOlderBuildStillRecordsIntoTheNewLayout() throws {
    try temporaryHistory { url in
        let t: Int64 = 900_000
        do {
            let store = try HistoryStore(url: url)
            for offset in [0, 15, 60, 75] { try store.append([example(UInt64(offset))], at: t + Int64(offset)) }
            try store.append([example(7200)], at: t + 7200)
        }
        // What the store wrote and pruned with before `recent` and `archive` existed.
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        let old = """
        INSERT OR REPLACE INTO samples SELECT id,\(t + 7215),7215,NULL,2,0,10 FROM subjects WHERE scope='System';
        INSERT OR REPLACE INTO samples SELECT id,\(t + 7215),7216,NULL,2,0,10 FROM subjects WHERE scope='System';
        DELETE FROM samples WHERE time < \(t + 30);
        """
        #expect(sqlite3_exec(db, old, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let points = try HistoryStore(url: url).series(scope: .system, selection: nil, seconds: 9000, now: t + 7215).points
        #expect(points.map(\.memory) == [75, 7200, 7216])
    }
}
