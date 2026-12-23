import Testing
import MacProbe
@testable import ProcessKit

@Test func systemLoadUsesAllCoresAndHandlesRollover() {
    let start = STCPUTicks(user: .max, system: 10, nice: 1, idle: 3)
    let end = STCPUTicks(user: 1, system: 12, nice: 2, idle: 18)
    #expect(start.utilization(since: nil) == nil)
    #expect(start.utilization(since: start) == nil)
    #expect(end.utilization(since: start) == 25)
}

@Test func categoriesPartitionFootprints() {
    let records: [Int32: Reading] = [
        1: Reading(id: .init(1, 1), parent: 0, name: "Google Chrome", path: "/Applications/Google Chrome.app.bundle/Contents/MacOS/Google Chrome", bytes: 60, cpu: 2),
        2: Reading(id: .init(2, 2), parent: 1, name: "helper", bytes: 30, cpu: 4),
        3: Reading(id: .init(3, 3), parent: 0, name: "codex", bytes: 50, cpu: 1),
        4: Reading(id: .init(4, 4), parent: 3, name: "node", bytes: 10, cpu: 6, project: .project("/tmp/a")),
        5: Reading(id: .init(5, 5), parent: 0, name: "App", path: "/Applications/App.app/Contents/MacOS/App", bytes: 40),
        6: Reading(id: .init(6, 1), parent: 5, name: "unrelated", bytes: 8)
    ]
    let forest = ProcessForest(records: records)
    let rows = forest.breakdown()
    #expect(rows.map(\.bytes) == [90, 50, 10, 40, 8])
    #expect(rows.map(\.cpu) == [6, 1, 6, nil, nil])
    #expect(rows.reduce(0) { $0 + $1.count } == records.count)
    #expect(rows.reduce(0) { $0 + $1.bytes } == forest.projects().reduce(0) { $0 + $1.bytes })
}

@Test func liveSystemOverview() async throws {
    let monitor = Monitor()
    let initial = await monitor.sample()
    #expect(initial.systemCPU == nil)
    // Short consecutive host_statistics calls can return the same cached ticks.
    var next = initial
    for _ in 0..<5 {
        try await Task.sleep(for: .milliseconds(500))
        next = await monitor.sample()
        if next.systemCPU != nil { break }
    }
    let measured = next.systemCPU
    let cpu = try #require(measured)
    #expect((0...100).contains(cpu))
    #expect(next.swapUsed != nil)
    #expect(next.resources.reduce(0) { $0 + $1.bytes } == next.projects.reduce(0) { $0 + $1.bytes })
    let top = next.projects.filter { $0.id.path != nil }.map(\.bytes)
    #expect(top == top.sorted(by: >))
}

@Test func companionHandlesMissingAndRoundedMemory() {
    func percent(_ used: UInt64?, _ total: UInt64) -> Int? {
        Snapshot(projects: [], pressure: .unknown, used: used, total: total).usedPercent
    }
    #expect(percent(nil, 100) == nil)
    #expect(percent(20, 0) == nil)
    #expect(percent(0, 100) == 0)
    #expect(percent(20, 24) == 83)
    #expect(percent(21, 24) == 88)
    #expect(percent(101, 100) == 100)
}

@Test func companionAndOverviewOnlyShowRankedProjects() {
    let groups: [Group] = [.apps, .project("/a"), .tools, .project("/b"), .project("/c"), .project("/d")]
    let snapshot = Snapshot(projects: groups.map { Project($0, []) }, pressure: .normal, used: 1, total: 2)
    #expect(snapshot.topProjects.map(\.id) == [.project("/a"), .project("/b"), .project("/c")])
}
