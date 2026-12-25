import Foundation
import SQLite3

// Confined to the monitor actor. No database work runs on the UI thread.
package final class HistoryStore {
    enum Failure: Error { case sqlite(Int32) }
    private var db: OpaquePointer?
    private var lastMaintenance: Int64?
    /// Old files keep every reading in one table, `samples`, keyed by (subject,time).
    private var split = true
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(reading url: URL) throws {
        try check(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil))
        sqlite3_busy_timeout(db, 200)
        // A file the app hasn't upgraded yet has no `recent` table: read the old layout.
        split = try table("recent")
    }

    package static func recentSystemHistory() throws -> [HistoryPoint] {
        let file = URL.applicationSupportDirectory.appending(path: "Stasis/history.sqlite")
        return try HistoryStore(reading: file).series(scope: .system, selection: nil, seconds: 900,
                                                      now: Int64(Date.now.timeIntervalSince1970)).points
    }

    // Each tick adds one reading per subject. In a table keyed (subject,time) each lands on a different leaf
    // page, so a 2 KB tick rewrote ~46 pages (~0.5 MB with the checkpoint). New readings go to `recent`, keyed
    // by time so a tick only touches its right edge. The hourly upkeep moves readings past the one-hour mark,
    // already thinned to one a minute, to `archive`, keyed by subject so reading one subject stays a seek.
    // `samples` stays a view over both, with triggers, so a build from before this layout still reads and records.
    init(url: URL? = nil) throws {
        let path: URL
        if let url { path = url }
        else {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true).appendingPathComponent("Stasis")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            path = root.appendingPathComponent("history.sqlite")
        }
        try check(sqlite3_open_v2(path.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil))
        sqlite3_busy_timeout(db, 200)
        try execute("""
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA wal_autocheckpoint=256;
        """)
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
            CREATE TABLE IF NOT EXISTS subjects(
              id INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT, token TEXT, name TEXT,
              UNIQUE(scope,token));
            """)
            // Upgrade in place: renaming keeps every row and costs no copy. Any failure rolls back to the old table.
            if try table("samples") { try execute("ALTER TABLE samples RENAME TO archive") }
            try execute("""
            CREATE TABLE IF NOT EXISTS archive(
              subject INTEGER, time INTEGER, memory INTEGER, cpu REAL, pressure INTEGER,
              swap INTEGER, traffic REAL, PRIMARY KEY(subject,time)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS recent(
              subject INTEGER, time INTEGER, memory INTEGER, cpu REAL, pressure INTEGER,
              swap INTEGER, traffic REAL, PRIMARY KEY(time,subject)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value INTEGER) WITHOUT ROWID;
            CREATE VIEW IF NOT EXISTS samples AS
              SELECT * FROM archive UNION ALL SELECT * FROM recent;
            CREATE TRIGGER IF NOT EXISTS samples_insert INSTEAD OF INSERT ON samples BEGIN
              INSERT OR REPLACE INTO recent VALUES
                (NEW.subject,NEW.time,NEW.memory,NEW.cpu,NEW.pressure,NEW.swap,NEW.traffic);
            END;
            CREATE TRIGGER IF NOT EXISTS samples_delete INSTEAD OF DELETE ON samples BEGIN
              DELETE FROM archive WHERE subject=OLD.subject AND time=OLD.time;
              DELETE FROM recent WHERE subject=OLD.subject AND time=OLD.time;
            END;
            """)
            let saved = try prepare("SELECT value FROM meta WHERE key='maintained'")
            defer { sqlite3_finalize(saved) }
            if try step(saved) { lastMaintenance = sqlite3_column_int64(saved, 0) }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func table(_ name: String) throws -> Bool {
        let query = try prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?")
        defer { sqlite3_finalize(query) }
        try bind(name, 1, query)
        return try step(query)
    }

    deinit { sqlite3_close(db) }

    private func check(_ result: Int32) throws {
        guard result == SQLITE_OK else { throw Failure.sqlite(result) }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil))
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw Failure.sqlite(SQLITE_ERROR) }
        return statement
    }

    private func step(_ statement: OpaquePointer) throws -> Bool {
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        guard result == SQLITE_DONE else { throw Failure.sqlite(result) }
        return false
    }

    private func bind(_ value: String, _ index: Int32, _ statement: OpaquePointer) throws {
        try check(sqlite3_bind_text(statement, index, value, -1, Self.transient))
    }

    func append(_ rows: [HistorySample], at time: Int64) throws {
        let add = try prepare("INSERT INTO subjects(scope,token,name) SELECT ?1,?2,?3 WHERE NOT EXISTS (SELECT 1 FROM subjects WHERE scope=?1 AND token=?2)")
        defer { sqlite3_finalize(add) }
        let insert = try prepare("""
        INSERT OR REPLACE INTO recent
        SELECT id,?,?,?,?,?,? FROM subjects WHERE scope=? AND token=?
        """)
        defer { sqlite3_finalize(insert) }
        let maintain = lastMaintenance.map { time - $0 >= 3600 } ?? true
        try execute("BEGIN IMMEDIATE")
        do {
            for row in rows {
                try bind(row.scope.rawValue, 1, add)
                try bind(row.key, 2, add)
                try bind(row.name, 3, add)
                _ = try step(add)
                sqlite3_reset(add)
                sqlite3_clear_bindings(insert)
                try check(sqlite3_bind_int64(insert, 1, time))
                if let value = row.memory { try check(sqlite3_bind_int64(insert, 2, Int64(value))) }
                if let value = row.cpu { try check(sqlite3_bind_double(insert, 3, value)) }
                if let value = row.pressure { try check(sqlite3_bind_int(insert, 4, value)) }
                if let value = row.swap { try check(sqlite3_bind_int64(insert, 5, Int64(value))) }
                if let value = row.traffic { try check(sqlite3_bind_double(insert, 6, value)) }
                try bind(row.scope.rawValue, 7, insert)
                try bind(row.key, 8, insert)
                _ = try step(insert)
                sqlite3_reset(insert)
            }
            if maintain {
                try archive(before: (time - 3600) / 60 * 60)
                try compact(at: time)
                try execute("INSERT OR REPLACE INTO meta VALUES('maintained',\(time))")
            }
            try execute("COMMIT")
            if maintain { lastMaintenance = time }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Keeps the latest reading per subject and minute, as `compact` would, in one pass sorted by subject.
    private func archive(before cutoff: Int64) throws {
        try execute("""
        INSERT OR REPLACE INTO archive SELECT subject,time,memory,cpu,pressure,swap,traffic FROM (
          SELECT *,ROW_NUMBER() OVER (PARTITION BY subject,time/60 ORDER BY time DESC) AS rank
          FROM recent WHERE time < \(cutoff)
        ) WHERE rank = 1 ORDER BY subject,time;
        DELETE FROM recent WHERE time < \(cutoff);
        """)
    }

    private func compact(at time: Int64) throws {
        // Keep a real reading per older bucket, never interpolate across sleep.
        try execute("DELETE FROM archive WHERE time < \(time - 604800)")
        for (age, width) in [(Int64(3600), 60), (86400, 300)] {
            let cutoff = (time - age) / Int64(width) * Int64(width)
            let start = lastMaintenance.map { ($0 - age) / Int64(width) * Int64(width) } ?? 0
            try execute("""
            DELETE FROM archive WHERE (subject,time) IN (
              SELECT subject,time FROM (
                SELECT subject,time,ROW_NUMBER() OVER
                  (PARTITION BY subject,time/\(width) ORDER BY time DESC) AS rank
                FROM archive WHERE time >= \(start) AND time < \(cutoff)
              ) WHERE rank > 1
            )
            """)
        }
        try execute("""
        DELETE FROM subjects WHERE NOT EXISTS (SELECT 1 FROM archive WHERE subject=subjects.id)
          AND id NOT IN (SELECT subject FROM recent)
        """)
    }

    func series(scope: HistoryScope, selection: Int64?, seconds: Int64, now: Int64) throws -> HistorySeries {
        let archive = split ? "archive" : "samples"
        let fresh = split ? " OR id IN (SELECT subject FROM recent WHERE time BETWEEN ?2 AND ?3)" : ""
        let options = try prepare("""
        SELECT id,name FROM subjects WHERE scope=?1 AND (EXISTS
          (SELECT 1 FROM \(archive) WHERE subject=subjects.id AND time BETWEEN ?2 AND ?3)\(fresh))
        ORDER BY name COLLATE NOCASE,id
        """)
        defer { sqlite3_finalize(options) }
        try bind(scope.rawValue, 1, options)
        try check(sqlite3_bind_int64(options, 2, now - seconds))
        try check(sqlite3_bind_int64(options, 3, now))
        var subjects = [HistorySubject]()
        while try step(options) {
            subjects.append(HistorySubject(id: sqlite3_column_int64(options, 0),
                                           name: String(cString: sqlite3_column_text(options, 1))))
        }
        let duplicates = Dictionary(grouping: subjects, by: \.name)
        subjects = subjects.map { item in
            guard (duplicates[item.name]?.count ?? 0) > 1 else { return item }
            return HistorySubject(id: item.id, name: "\(item.name) · #\(item.id)")
        }
        let selected = subjects.first { $0.id == selection } ?? subjects.first
        var points = [HistoryPoint]()
        if let selected {
            let columns = "SELECT time,memory,cpu,pressure,swap,traffic FROM"
            let range = "WHERE subject=?1 AND time BETWEEN ?2 AND ?3"
            let query = try prepare("""
            \(columns) \(archive) \(range)\(split ? " UNION ALL \(columns) recent \(range)" : "") ORDER BY time
            """)
            defer { sqlite3_finalize(query) }
            try check(sqlite3_bind_int64(query, 1, selected.id))
            try check(sqlite3_bind_int64(query, 2, now - seconds))
            try check(sqlite3_bind_int64(query, 3, now))
            func number(_ column: Int32) -> Double? {
                sqlite3_column_type(query, column) == SQLITE_NULL ? nil : sqlite3_column_double(query, column)
            }
            while try step(query) {
                points.append(HistoryPoint(id: sqlite3_column_int64(query, 0), memory: number(1), cpu: number(2),
                                           pressure: number(3), swap: number(4), traffic: number(5)))
            }
        }
        return HistorySeries(subjects: subjects, selected: selected, points: points)
    }
}
