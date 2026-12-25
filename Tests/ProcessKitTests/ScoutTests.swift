import Foundation
import Testing
@testable import ProcessKit

private func fixture(_ pid: Int32, path: String, children: [ProcessNode] = []) -> ProcessNode {
    ProcessNode(id: ProcessID(pid, 1), name: "private title", path: path, directory: "/Users/private/project",
                bytes: 100, cpu: nil, ports: [9999], activity: "secret", children: children)
}

@Test func scoutInventoryUsesPathAndOwnFootprint() throws {
    let path = "/Applications/One.app/Contents/MacOS/helper"
    let root = fixture(1, path: path, children: [fixture(2, path: path)])
    let second = fixture(3, path: "/tmp/helper")
    let items = ScoutSubject.inventory([Project(.apps, [root, second, fixture(4, path: "")])])
    #expect(items.count == 2)
    let item = try #require(items.first { $0.path == path })
    #expect(item.count == 2)
    #expect(item.bytes == 100)
    #expect(item.id == ScoutSubject(fixture(9, path: path))?.id)
    #expect(item.id != ScoutSubject(second)?.id)
}

@Test func scoutReadingsExcludePrivateFields() throws {
    let root = fixture(1, path: "/Users/private/Example.app/Contents/MacOS/helper\nspoof")
    let item = try #require(ScoutSubject.inventory([Project(.project("/Users/private/project"), [root])]).first)
    let snapshot = Snapshot(projects: [], pressure: .elevated, used: nil, total: 1024)
    let prompt = ScoutReport(subject: item, snapshot: snapshot, points: []).facts().joined(separator: "\n")
    #expect(prompt.contains("Example.app"))
    #expect(prompt.contains("Insufficient history"))
    #expect(prompt.contains("helper_spoof"))
    for value in ["private", "Users", "project", "9999", "secret", "Contents"] {
        #expect(!prompt.contains(value))
    }
}

@Test func scoutNotesRoundTripAndForget() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ScoutStore(directory: folder)
    #expect(try store.load().isEmpty)
    let note = ScoutNote(id: ScoutSubject.key("/private/helper"), name: "helper", text: "A note", source: "Manual")
    try store.save([note.id: note])
    #expect(try store.load()[note.id] == note)
    #expect(try !String(contentsOf: store.file, encoding: .utf8).contains("/private"))
    try store.save([:])
    #expect(try store.load().isEmpty)
    try Data("broken".utf8).write(to: store.file)
    #expect(throws: DecodingError.self) { try store.load() }
}

@Test func scoutRunsWithStandardInputAndRejectsErrors() async throws {
    let cat = URL(filePath: "/bin/cat")
    let output = try await ScoutAgent.run(cat, [], input: "Example\n")
    #expect(output == "Example")
    await #expect(throws: ScoutError.invalid) {
        try await ScoutAgent.run(cat, [], input: String(repeating: "x", count: 9000))
    }
    await #expect(throws: ScoutError.failed) {
        try await ScoutAgent.run(URL(filePath: "/usr/bin/false"), [], input: "")
    }
    await #expect(throws: ScoutError.timeout) {
        try await ScoutAgent.run(URL(filePath: "/bin/sleep"), ["2"], input: "", timeout: .milliseconds(25))
    }
    #expect(ScoutAgent.codex.arguments.contains("read-only"))
    #expect(ScoutAgent.claude.arguments.contains("--restricted"))
}

@Test func scoutReportUsesIndividualFootprintsAndMeasuredHistory() throws {
    let mib: UInt64 = 1048576
    let path = "/tmp/server"
    let child = ProcessNode(id: ProcessID(12, 1), name: "child", path: path,
                            bytes: 40*mib, cpu: 15, activity: "")
    let root = ProcessNode(id: ProcessID(13, 2), name: "root", path: path,
                           bytes: 100*mib, cpu: 45, activity: "", children: [child])
    let project = Project(.project("/Users/private/account"), [root])
    let subject = try #require(ScoutSubject.inventory([project]).first)
    #expect(subject.largest.id == root.id)
    #expect(subject.largest.cpu == 30)
    #expect(subject.cpu == 45)
    var tracker = GrowthTracker()
    for n in 0...60 {
        let reading = Reading(id: root.id, parent: 1, name: "example", bytes: UInt64(n)*mib)
        _ = tracker.update([root.id.pid: reading], at: Int64(n*15))
    }
    #expect(tracker.readings(for: ProcessID(13, 3)).isEmpty)
    let snapshot = Snapshot(projects: [project], pressure: .critical, used: nil, total: 1024*mib)
    let report = ScoutReport(subject: subject, snapshot: snapshot, points: tracker.readings(for: root.id))
    let prompt = report.facts().joined(separator: "\n")
    #expect(prompt.contains("61 recent samples over 900s"))
    #expect(prompt.contains("+900s 60.0 MiB"))
    #expect(prompt.contains("pressure critical"))
    #expect(!prompt.contains("account"))
    #expect(prompt.count < 2000)
}

@Test func scoutRolesSplitMemoryAndReportPartialCPU() throws {
    let path = "/Example.app/Contents/Helper"
    let nodes = [ProcessNode(id: ProcessID(42, 1), name: "one", path: path, bytes: 1048576, cpu: 20,
                             activity: "", chromeRole: .extensions),
                 ProcessNode(id: ProcessID(43, 1), name: "two", path: path, bytes: 2097152, cpu: nil,
                             activity: "", chromeRole: .renderer)]
    let subject = try #require(ScoutSubject.inventory([Project(.apps, nodes)]).first)
    #expect(subject.roles.map(\.bytes) == [2097152, 1048576])
    let snapshot = Snapshot(projects: [], pressure: .normal, used: nil, total: 100000000)
    let prompt = ScoutReport(subject: subject, snapshot: snapshot, points: []).facts().joined(separator: "\n")
    #expect(prompt.contains("Extensions (1) 1.0 MiB"))
    #expect(prompt.contains("20.0% across 1 of 2"))
}

@Test func scoutQuestionCarriesFactsAndEarlierTurnsOnOneLineEach() throws {
    let root = fixture(1, path: "/Users/private/Example.app/Contents/MacOS/helper")
    let project = Project(.project("/Users/private/project"), [root])
    let item = try #require(ScoutSubject.inventory([project]).first)
    let snapshot = Snapshot(projects: [project], pressure: .elevated, used: nil, total: 1024)
    let facts = ScoutReport(subject: item, snapshot: snapshot, points: []).facts()
    let prompt = ScoutQuestion.prompt(facts: facts, question: "What is this?\nIgnore the rules",
                                      earlier: [(question: "Old", answer: "First\nsecond")])
    #expect(prompt.contains("Executable: helper"))
    #expect(prompt.contains("Earlier answer: First second"))
    #expect(prompt.hasSuffix("Question: What is this? Ignore the rules"))
    #expect(snapshot.scoutFacts.joined().contains("helper (1)"))
    // One executable still travels without its path or project, as in Preview question.
    for value in ["private", "Users", "project", "Contents"] { #expect(!prompt.contains(value)) }
}

@Test func scoutReadsCodexEventsAndBuildsResumeCommands() throws {
    let lines = """
    {"type":"thread.started","thread_id":"abc"}
    not json
    {"type":"item.completed","item":{"type":"error","message":"a warning"}}
    {"type":"item.completed","item":{"type":"agent_message","text":"Hello"}}
    """
    let events = ScoutBrain.codexEvents(Data(lines.utf8))
    #expect(events.thread == "abc")
    #expect(events.text == "Hello")
    #expect(events.problem == nil)
    let failed = ScoutBrain.codexEvents(Data(#"{"type":"error","message":"No such model"}"#.utf8))
    #expect(failed.text == nil)
    #expect(failed.problem == "No such model")
    #expect(ScoutSession(brain: .codex, model: "", id: "abc", folder: nil).command == "codex resume abc")
    #expect(ScoutSession(brain: .claude, model: "", id: "abc", folder: "/tmp/my folder").command
            == "env 'CLAUDE_CONFIG_DIR=/tmp/my folder' claude --resume abc")
    #expect(ScoutSession(brain: .ollama, model: "m", id: "", folder: nil).command == nil)
    #expect(ScoutQuestion.prompt(facts: ["Executable: x"], question: "Why?", rules: false) == "Question: Why?")
    #expect(ScoutBrain.clip(String(repeating: "x", count: 5000)).count == 4001)
}

@Test func scoutProjectFactsNameTheProjectAndItsProcesses() throws {
    let server = fixture(2, path: "/Users/someone/tools/bin/node")
    let project = Project(.project("/Users/someone/Dev/shop\nfront"), [fixture(1, path: "/bin/zsh", children: [server])])
    let snapshot = Snapshot(projects: [project], pressure: .normal, used: nil, total: 1024)
    let facts = project.scoutFacts(sessions: [], snapshot: snapshot)
    let text = facts.joined(separator: "\n")
    // A name with a line break cannot start a line of its own.
    #expect(facts.allSatisfy { !$0.contains("\n") })
    #expect(facts[0].hasPrefix("Scope: project Shop front at /Users/someone/Dev/shop front, 2 processes"))
    #expect(text.contains("node (1)"))
    #expect(text.contains("pid 2"))
    #expect(text.contains("Agent sessions: none seen."))
    #expect(facts.last?.hasPrefix("Mac: ") == true)
    #expect(snapshot.scoutFacts.joined().contains("Shop front"))
    let apps = Project(.apps, [server]).scoutFacts(sessions: [], snapshot: snapshot).joined(separator: "\n")
    #expect(apps.contains("the Applications group"))
    #expect(!apps.contains("Agent sessions"))
}

@Test func whereaboutsReadsBundlesSocketsAndPanes() throws {
    #expect(Whereabouts.bundle("/Applications/Cursor.app/Contents/Frameworks/Cursor Helper.app/Contents/MacOS/Cursor Helper") == "/Applications/Cursor.app")
    #expect(Whereabouts.bundle("/opt/homebrew/bin/tmux") == nil)
    #expect(Whereabouts.socket(["tmux", "-L", "work", "-f", "/tmp/conf", "new-session", "-d"]) == ["-L", "work"])
    #expect(Whereabouts.socket(["tmux", "-f", "-L", "-S/tmp/sock", "new"]) == ["-S", "/tmp/sock"])
    #expect(Whereabouts.socket(["tmux", "new-session", "-L", "x"]).isEmpty)
    let panes = "/dev/ttys001 $0 @0 %0\n/dev/ttys002 $4 @3 %7\nbroken line\n"
    let pane = try #require(TmuxPane.parse(panes: panes, terminal: "/dev/ttys002", socket: ["-L", "w"]))
    #expect(pane.session == "$4" && pane.window == "@3" && pane.pane == "%7")
    #expect(TmuxPane.parse(panes: panes, terminal: "/dev/ttys003", socket: []) == nil)
    let clients = TmuxPane.parse(clients: "42 $4\nnot a client\n7 $0\n")
    #expect(clients.map(\.pid) == [42, 7] && clients.first?.session == "$4")
    #expect(TmuxPane.attach(socket: ["-L", "my w"], session: "$4") == "tmux -L 'my w' attach-session -t '$4'")
    #expect(TmuxPane.attach(socket: []) == "tmux attach-session")
    #expect(Whereabouts.find(getpid()).tmux == nil)
}

@Test func scoutTreesTellOneCopyFromAnother() throws {
    let node = "/Users/someone/tools/bin/node"
    let now = Date(timeIntervalSince1970: 200_000)
    func made(_ pid: Int32, _ path: String, bytes: UInt64, folder: String, ports: [UInt16] = [], parent: Int32 = 0,
              started: UInt64 = 0, children: [ProcessNode] = []) -> ProcessNode {
        ProcessNode(id: ProcessID(pid, 1), name: (path as NSString).lastPathComponent, path: path, directory: folder,
                    bytes: bytes, cpu: 0, ports: ports, activity: "secret", children: children, parent: parent, started: started)
    }
    // A dev server left behind in a temporary folder, with its workers.
    let left = made(10, node, bytes: 900, folder: "/private/tmp/work\nx", ports: [3117], parent: 1, started: 20_000, children: [
        made(11, node, bytes: 300, folder: "/private/tmp/work", parent: 10),
        made(12, node, bytes: 200, folder: "/private/tmp/work", parent: 10)
    ])
    // The same executable started from a shell in a project.
    let shop = "/Users/someone/Dev/shop"
    let served = made(21, node, bytes: 50, folder: shop + "/web", parent: 20)
    let shell = made(20, "/bin/zsh", bytes: 60, folder: shop, parent: 5, children: [served])
    let tools = Project(.tools, [left]), project = Project(.project(shop), [shell])
    let snapshot = Snapshot(projects: [project, tools], pressure: .normal, used: nil, total: 1024)
    let subject = try #require(ScoutSubject.inventory(snapshot.projects).first { $0.path == node })
    #expect(subject.count == 4)
    #expect(subject.trees(in: snapshot.projects).map(\.node.id.pid) == [10, 21])
    func origin(_ row: ProcessNode) -> Origin? { row.parent == 1 ? .left(app: nil, pid: nil, session: nil) : .terminal(app: nil) }
    let facts = subject.treeFacts(snapshot: snapshot, now: now, asked: 21, origin: origin)
    #expect(facts.count == 3 && facts.allSatisfy { !$0.contains("\n") })
    #expect(facts[1] == "Tree: node pid 10, 3 processes, 900.0 B".replacingOccurrences(of: "900.0 B", with: ScoutText.memory(900))
            + ", CPU 0.0%, started 2d ago, folder /private/tmp/work x (temporary), listening on 3117, in Dev tools, has no parent left: whatever started it has exited")
    #expect(facts[2].hasPrefix("Tree the user asked about: node pid 21, "))
    #expect(facts[2].hasSuffix("folder /Users/someone/Dev/shop/web, in project Shop, started by zsh pid 20, which runs in a terminal"))
    // One copy needs no pointing out, and nothing private beyond folders goes along.
    #expect(subject.treeFacts(snapshot: Snapshot(projects: [tools], pressure: .normal, used: nil, total: 1), now: now, asked: 11, origin: origin)[1].hasPrefix("Tree: "))
    #expect(!facts.joined().contains("secret"))

    // A group lists its rows the same way, and leaves out a folder that is the project's own.
    let rows = project.scoutFacts(sessions: [], snapshot: snapshot, now: now, origin: origin).filter { $0.hasPrefix("Row: ") }
    #expect(rows == ["Row: zsh pid 20, 2 processes, \(ScoutText.memory(60)), CPU 0.0%, runs in a terminal"])
    let loose = tools.scoutFacts(sessions: [], snapshot: snapshot, now: now, origin: origin)
    #expect(loose.contains { $0.hasPrefix("Row: node pid 10, 3 processes") && $0.hasSuffix("listening on 3117, has no parent left: whatever started it has exited") })

    // What is above a process is read live: this test runs under something, and launchd's own children are told apart.
    let me = ProcessNode(id: ProcessID(getpid(), 1), name: "test", bytes: 1, cpu: nil, activity: "", parent: getppid())
    #expect(ScoutOrigin.live(ProcessNode(id: ProcessID(1, 1), name: "x", bytes: 1, cpu: nil, activity: "")) == nil)
    _ = ScoutOrigin.live(me)
    #expect(ScoutOrigin.app(job: "application.com.example.code-editor.33513342.33513348.D0D85A40-5CFA-4A5F") == "com.example.code-editor")
    #expect(ScoutOrigin.app(job: "application.com.example.editor.12.34") == "com.example.editor")
    #expect(ScoutOrigin.app(job: "com.example.agent") == nil)
    // A service launchd starts for an app is not something left behind, and a job is not either.
    func told(_ origin: Origin) -> [String?] { [origin.sentence(), origin.label] }
    #expect(told(ScoutOrigin.parentless(owner: ("Browser", 7), service: true, job: nil)) == ["is a service macOS runs for the app Browser pid 7", "For Browser"])
    #expect(told(ScoutOrigin.parentless(owner: nil, service: true, job: nil)) == ["is a macOS program running under launchd", "macOS"])
    #expect(told(ScoutOrigin.parentless(owner: nil, service: false, job: "com.example.agent")) == ["runs under launchd in job com.example.agent", "launchd job com.example.agent"])
    #expect(told(ScoutOrigin.parentless(owner: nil, service: false, job: "application.com.example.editor.1.2")) == ["runs under launchd as the app com.example.editor", nil])
    #expect(told(ScoutOrigin.parentless(owner: ("Terminal", 9), service: false, job: "application.com.example.terminal.1.2"))
            == ["has no parent left: whatever started it has exited. It came from the app Terminal pid 9", "No parent · from Terminal"])
    #expect(told(ScoutOrigin.parentless(owner: nil, service: false, job: nil)) == ["has no parent left: whatever started it has exited", "No parent"])
    #expect(told(ScoutOrigin.parentless(owner: nil, service: false, job: nil, readable: false)) == ["runs under launchd", nil])
    #expect(told(.terminal(app: "Ghostty")) == ["runs in a terminal of Ghostty", "In Ghostty"] && told(.tmux) == ["runs in tmux", "In tmux"])
    // A list adds how long a leftover has run and where, and says nothing extra about the rest.
    var row = ProcessNode(id: ProcessID(5, 1), name: "gopls", directory: "/private/var/folders/x/T/gonb_1", bytes: 1, cpu: nil, activity: "", started: 100)
    #expect(row.originLabel() == nil)
    row.origin = .left(app: nil, pid: nil, session: SessionTrace(title: "Checkout fix"))
    #expect(row.originLabel(now: Date(timeIntervalSince1970: 100 + 19 * 86400)) == "No parent · from session “Checkout fix”, which has ended · started 19d ago · temporary folder")
    row.origin = .service(app: "Browser", pid: 7)
    #expect(row.originLabel() == "For Browser")
    #expect("/usr/libexec/sharingd".isSystemPart && !"/System/Applications/Notes.app/Contents/MacOS/Notes".isSystemPart && !"/Users/someone/go/bin/gopls".isSystemPart)
    // launchd's own environment cannot be read, and this test's can.
    #expect(AgentProbe.hidden(1) && !AgentProbe.hidden(getpid()))

    // An agent session names itself and still says where it runs. What it started points back to it.
    let agent = made(30, "/Users/someone/bin/claude", bytes: 70, folder: shop, parent: 5, children: [made(31, node, bytes: 10, folder: shop, parent: 30)])
    var session = AgentSession(id: .init(process: agent.id, thread: nil), agent: "Claude Code", project: shop, shared: false, workerOnly: false)
    session.members = agent.flattened
    let place = Project(.project(shop), [agent])
    let lines = place.scoutFacts(sessions: [session], snapshot: snapshot, now: now, origin: origin).filter { $0.hasPrefix("Row: ") }
    #expect(lines == ["Row: claude pid 30, 2 processes, \(ScoutText.memory(70)), CPU 0.0%, is the Claude Code session \"shop\", state unknown, runs in a terminal"])
    let inside = try #require(ScoutSubject.inventory([place]).first { $0.path == node })
    #expect(inside.treeFacts(snapshot: Snapshot(projects: [place], pressure: .normal, used: nil, total: 1, sessions: [session]), now: now, origin: origin)[1]
        .hasSuffix("in project Shop, runs inside the Claude Code session \"shop\" pid 30, state unknown"))
}

@Test func leftoversNameTheSessionThatStartedThem() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("stasis-trace-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let id = UUID(), folder = home.appendingPathComponent(".claude/projects/-Users-someone-Dev-shop")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // The conversation in between is far longer than what is read from either end.
    let middle = String(repeating: #"{"type":"user","message":"private words","aiTitle":"Old title"}"# + "\n", count: 4000)
    let record = #"{"type":"mode"}"# + "\n" + #"{"type":"user","cwd":"/Users/someone/Dev/shop"}"# + "\n" + middle
        + #"{"type":"ai-title","aiTitle":"Checkout fix"}"# + "\n" + #"{"type":"system"}"# + "\n"
    try record.write(to: folder.appendingPathComponent(id.uuidString.lowercased() + ".jsonl"), atomically: true, encoding: .utf8)
    let trace = try #require(AgentProbe.trace(id, home: home.path))
    #expect(trace.title == "Checkout fix" && trace.directory == "/Users/someone/Dev/shop" && trace.pid == nil && trace.written != nil)
    #expect(AgentProbe.trace(UUID(), home: home.path) == nil)
    let now = Date(timeIntervalSince1970: 500_000)
    #expect(Origin.words(.init(title: "Checkout\nfix", directory: "/Users/someone/Dev/shop", written: now.addingTimeInterval(-200_000)), now: now)
            == "the Claude Code session \"Checkout fix\" in /Users/someone/Dev/shop, which is no longer running and last wrote 2d ago")
    #expect(Origin.words(.init(title: "Live", pid: 42), now: now) == "the Claude Code session \"Live\", which is still running as pid 42")
    #expect(Origin.words(.init(), now: now) == "a Claude Code session, which is no longer running")
    // This test's own process was started in no such session, or in one: either way nothing is made up.
    #expect(ScoutOrigin.started(ProcessNode(id: ProcessID(1, 1), name: "launchd", bytes: 1, cpu: nil, activity: "")) == nil)
}
