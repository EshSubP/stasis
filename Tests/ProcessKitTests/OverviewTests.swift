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

@Test func categoriesMatchTheListsTheyOpen() {
    let chat = "/Applications/ChatGPT.app/Contents", chrome = "/Applications/Google Chrome.app/Contents"
    let work = Group.project("/Users/example/Dev/a")
    let forest = ProcessForest(records: [
        // An app whose helper is named like an agent is listed whole under Applications.
        1: Reading(id: .init(1, 1), parent: 0, name: "ChatGPT", path: chat + "/MacOS/ChatGPT", bytes: 10),
        2: Reading(id: .init(2, 2), parent: 1, name: "Codex (Renderer)", path: chat + "/Frameworks/Codex (Renderer).app/Contents/MacOS/Codex (Renderer)", bytes: 20),
        3: Reading(id: .init(3, 3), parent: 0, name: "Google Chrome", path: chrome + "/MacOS/Google Chrome", bytes: 100),
        4: Reading(id: .init(4, 4), parent: 3, name: "Google Chrome Helper", path: chrome + "/Frameworks/Helper.app/Contents/MacOS/Google Chrome Helper", bytes: 200),
        // A browser that a project's test run opened is listed with the project.
        5: Reading(id: .init(5, 5), parent: 0, name: "node", path: "/Users/example/bin/node", bytes: 1, project: work),
        6: Reading(id: .init(6, 6), parent: 5, name: "Google Chrome", path: chrome + "/MacOS/Google Chrome", bytes: 2),
        7: Reading(id: .init(7, 7), parent: 0, name: "claude", path: "/Users/example/bin/claude", bytes: 4, project: work),
        8: Reading(id: .init(8, 8), parent: 0, name: "daemon", path: "/usr/libexec/daemon", bytes: 8)
    ])
    let rows = Dictionary(uniqueKeysWithValues: forest.breakdown().map { ($0.id, $0.bytes) })
    let groups = Dictionary(uniqueKeysWithValues: forest.projects().map { ($0.id, $0.bytes) })
    #expect(rows[.applications] == 30 && rows[.browsers] == 300)
    #expect(rows[.applications]! + rows[.browsers]! == groups[.apps])
    #expect(rows[.agents] == 4 && rows[.development] == 3)
    #expect(rows[.agents]! + rows[.development]! == groups[work])
    #expect(rows[.other] == groups[.other])
}

@Test func memoryInUseAddsUp() {
    let gb: UInt64 = 1_073_741_824
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 1), parent: 0, name: "App", path: "/Applications/App.app/Contents/MacOS/App", bytes: 10 * gb, compressed: 7 * gb),
        2: Reading(id: .init(2, 2), parent: 1, name: "helper", bytes: 2 * gb, compressed: gb),
        // Not measured: all of it counts as in memory.
        3: Reading(id: .init(3, 3), parent: 0, name: "daemon", path: "/usr/libexec/daemon", bytes: gb)
    ])
    let rows = forest.breakdown()
    let apps = rows.first { $0.id == .applications }
    #expect(apps?.compressed == 8 * gb && apps?.resident == 4 * gb)
    #expect(rows.first { $0.id == .other }?.resident == gb)
    #expect(forest.projects().first { $0.id == .apps }?.processes.first?.compressed == 8 * gb)

    func snapshot(used: UInt64?, compressor: Compressor?, rows: [ResourceUsage]) -> Snapshot {
        Snapshot(projects: [], pressure: .normal, used: used, total: 16 * gb, swapUsed: 3 * gb, resources: rows, compressor: compressor)
    }
    let store = Compressor(occupied: 2 * gb, holds: 9 * gb)
    let account = snapshot(used: 9 * gb, compressor: store, rows: rows).account
    // 13 GB held by processes: 5 in memory and 8 compressed. 9 GB in use: those 5, the 2 the store takes, and 2 for macOS.
    #expect(account == MemoryAccount(footprint: 13 * gb, resident: 5 * gb, compressed: 8 * gb, store: 2 * gb, system: 2 * gb,
                                     available: 7 * gb, used: 9 * gb, total: 16 * gb, swap: 3 * gb))
    // Footprints can count shared memory twice. The parts still fit inside what is in use.
    let tight = snapshot(used: 6 * gb, compressor: store, rows: rows).account
    #expect(tight?.resident == 4 * gb && tight?.system == 0)
    #expect(tight.map { $0.resident + $0.store + $0.system } == 6 * gb)
    // Without the split there is nothing to add up.
    #expect(snapshot(used: 9 * gb, compressor: nil, rows: rows).account == nil)
    #expect(snapshot(used: 9 * gb, compressor: store, rows: [ResourceUsage(id: .other, count: 1, bytes: gb)]).account == nil)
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
    // This Mac reports how much of each process is compressed, and the parts of the memory in use add up.
    let account = try #require(next.account)
    #expect(account.resident + account.compressed == account.footprint)
    #expect(account.resident + account.store + account.system == account.used)
    func gb(_ n: UInt64) -> String { String(format: "%.2f", Double(n) / 1_073_741_824) }
    print("LIVE held \(gb(account.footprint)) = in memory \(gb(account.resident)) + compressed \(gb(account.compressed))")
    print("LIVE used \(gb(account.used)) = processes \(gb(account.resident)) + store \(gb(account.store)) + system \(gb(account.system)); holds \(gb(next.compressor?.holds ?? 0)), swap \(gb(account.swap ?? 0))")
    for row in next.resources { print("LIVE \(row.id.rawValue): in memory \(gb(row.resident)), compressed \(gb(row.compressed ?? 0)), total \(gb(row.bytes))") }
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
