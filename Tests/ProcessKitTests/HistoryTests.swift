import Foundation
import Testing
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
