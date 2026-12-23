import Testing
import Foundation
@testable import ProcessKit

@Test func dedicatedAndSharedAccounting() {
    let records: [Int32: Reading] = [
        1: Reading(id: .init(1, 1), parent: 0, name: "codex", bytes: 90),
        2: Reading(id: .init(2, 2), parent: 1, name: "worker", bytes: 15),
        3: Reading(id: .init(3, 3), parent: 2, name: "child", bytes: 10),
        4: Reading(id: .init(4, 4), parent: 2, name: "claude", bytes: 50),
        5: Reading(id: .init(5, 1), parent: 4, name: "reused", bytes: 123)
    ]
    let thread = UUID()
    var index = AgentIndex()
    index.add(.init(1, 1), agent: "server", shared: true)
    index.add(.init(1, 1), agent: "Codex", thread: thread, workerOnly: true)
    index.add(.init(1, 1), agent: "Codex", thread: UUID(), workerOnly: true)
    index.owners[.init(2, 2)] = .init(process: .init(1, 1), thread: thread)
    index.add(.init(4, 4), agent: "Claude Code")
    let sessions = index.sessions(records)
    #expect(sessions.map(\.bytes) == [50, 25, 0, 90])
    #expect(Set(sessions.flatMap(\.members).map(\.id)).count == 4)
    #expect(sessions.last?.shared == true)
}

@Test func detectLaunchRoles() {
    let uuid = UUID()
    #expect(AgentLaunch.parse(["-c", "option", "app-server"], claude: false).kind == .server)
    #expect(AgentLaunch.parse(["sandbox", "exec"], claude: false).kind == .infrastructure)
    #expect(AgentLaunch.parse(["--resume", Substring(uuid.uuidString)], claude: true).session == uuid)
    #expect(AgentLaunch.parse(["--", "--resume", Substring(uuid.uuidString)], claude: true).session == nil)
}

@Test func liveSessionCounts() async {
    let sessions = await Monitor().sample(includeAgents: true).sessions
    if let current = AgentProbe.workerID(getpid()) {
        print("Test process has a matching session:", sessions.contains { $0.id.thread == current })
        print("Test process correctly attributed:", sessions.contains { $0.id.thread == current && $0.members.contains { $0.id.pid == getpid() } })
    }
    let ids = sessions.flatMap(\.members).map(\.id)
    #expect(Set(ids).count == ids.count)
    for (kind, rows) in Dictionary(grouping: sessions, by: \.agent) {
        print(kind, rows.count, "with UUID", rows.filter { $0.id.thread != nil }.count, "with project", rows.filter { !$0.project.isEmpty }.count, "with processes", rows.filter { !$0.members.isEmpty }.count)
    }
}

@Test func claudeRegistrationMatchesProcessStart() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = base.appendingPathComponent(".claude/sessions")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let id = UUID()
    let json = """
    {"pid":42,"sessionId":"\(id.uuidString)","cwd":"/example","procStart":"Thu Jan  1 00:00:10 1970"}
    """
    try Data(json.utf8).write(to: folder.appendingPathComponent("42.json"))
    #expect(AgentProbe.claude(42, start: 10, home: base.path)?.sessionId == id)
    #expect(AgentProbe.claude(42, start: 10000, home: base.path) == nil)
}

@Test func displayOrderSurvivesWorkerChanges() {
    var index = AgentIndex()
    let server = ProcessID(10, 1)
    let first = UUID(), second = UUID()
    index.add(server, agent: "Codex", thread: first, workerOnly: true)
    index.add(server, agent: "Codex", thread: second, workerOnly: true)
    let worker = Reading(id: .init(20, 2), parent: 10, name: "worker", bytes: 800)
    func order(_ owner: UUID) -> [AgentSession.Key] {
        index.owners[worker.id] = .init(process: server, thread: owner)
        return index.sessions([20: worker]).sorted(by: AgentSession.displayOrder).map(\.id)
    }
    #expect(order(first) == order(second))
}
