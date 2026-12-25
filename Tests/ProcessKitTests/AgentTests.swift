import Testing
import Foundation
import MacProbe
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

@Test func probeMemoAsksEachProcessOnce() {
    var asked = [ProcessID]()
    let memo = ProbeMemo { record in
        asked.append(record.id)
        return ProbeMemo.Probed(candidate: .claude, launch: AgentLaunch(kind: .claude), folder: "/data/\(record.id.start)")
    }
    var claude = Reading(id: .init(42, 100), parent: 1, name: "claude", path: "/bin/claude")
    let other = Reading(id: .init(43, 100), parent: 1, name: "zsh", path: "/bin/zsh")
    _ = memo.update([42: claude, 43: other])
    _ = memo.update([42: claude, 43: other])
    #expect(asked.count == 2)
    #expect(memo.update([42: claude])[claude.id]?.folder == "/data/100")
    // The process exited: its entry goes.
    #expect(memo.count == 1)
    // The PID now belongs to a new process, which must not be served the old answer.
    claude = Reading(id: .init(42, 200), parent: 1, name: "claude", path: "/bin/claude")
    #expect(memo.update([42: claude])[claude.id]?.folder == "/data/200")
    #expect(asked.suffix(1) == [claude.id])
    // The same process exec'd another program.
    claude.path = "/usr/local/bin/claude"
    _ = memo.update([42: claude])
    #expect(asked.count == 4)
    #expect(memo.count == 1)
}

@Test func probeMemoRetriesAnUnreadableLaunch() {
    var asked = 0
    let memo = ProbeMemo { _ in asked += 1; return nil }
    let record = Reading(id: .init(42, 100), parent: 1, name: "claude", path: "/bin/claude")
    #expect(memo.update([42: record]).isEmpty)
    #expect(memo.update([42: record]).isEmpty)
    #expect(asked == 2)
}

@Test func registrationIsReadAgainWhenRewritten() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = base.appendingPathComponent("42.json")
    let registrations = Registrations()
    var decodes = 0
    func read() -> String? {
        registrations.read(file.path) { data in
            decodes += 1
            return try? JSONDecoder().decode(AgentProbe.ClaudeMetadata.self, from: data)
        }?.status
    }
    func write(_ status: String, modified: Date) throws {
        let json = """
        {"pid":42,"sessionId":"\(UUID().uuidString)","cwd":"/example","procStart":"Thu Jan  1 00:00:10 1970","status":"\(status)"}
        """
        try Data(json.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }
    try write("busy", modified: Date(timeIntervalSince1970: 1_000))
    #expect(read() == "busy")
    #expect(read() == "busy")
    #expect(decodes == 1)
    // Same size, new time.
    try write("idle", modified: Date(timeIntervalSince1970: 2_000))
    #expect(read() == "idle")
    #expect(decodes == 2)
    // New size, same time.
    try write("waiting", modified: Date(timeIntervalSince1970: 2_000))
    #expect(read() == "waiting")
    #expect(decodes == 3)
    try FileManager.default.removeItem(at: file)
    #expect(read() == nil)
}

@Test func traceFindsALiveSessionByItsFile() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = base.appendingPathComponent("sessions")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    var info = STProcess()
    #expect(st_read_process(getpid(), &info))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    func write(_ pid: Int32, _ id: UUID, start: UInt64) throws {
        let json = """
        {"pid":\(pid),"sessionId":"\(id.uuidString)","cwd":"/example/\(pid)","name":"title \(pid)",\
        "procStart":"\(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(start))))"}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("\(pid).json"))
    }
    let id = UUID()
    try write(getpid(), id, start: info.start_seconds)
    #expect(AgentProbe.trace(id, home: "/nonexistent", folder: base.path)?.pid == getpid())
    // The file was left by an earlier process with this PID.
    try write(getpid(), id, start: info.start_seconds - 3600)
    #expect(AgentProbe.trace(id, home: "/nonexistent", folder: base.path) == nil)
    #expect(AgentProbe.trace(UUID(), home: "/nonexistent", folder: base.path) == nil)
}
