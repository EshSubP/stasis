import Testing
import Foundation
@testable import ProcessKit

private let a = Group.project("/Users/example/Dev/a")
private let b = Group.project("/Users/example/Dev/b")

@Test func projectsAndAncestry() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 10), parent: 0, name: "zsh", bytes: 20, cpu: 4, project: a),
        2: Reading(id: .init(2, 20), parent: 1, name: "node", bytes: 40, cpu: 5, ports: [3000, 3000]),
        3: Reading(id: .init(3, 30), parent: 1, name: "postgres", bytes: 30, cpu: 1, project: b),
        4: Reading(id: .init(4, 40), parent: 2, name: "worker", bytes: 10, cpu: 2)
    ])
    let groups = forest.projects()
    #expect(groups.map(\.id) == [a, b])
    #expect(groups.map(\.bytes) == [70, 30])
    #expect(groups[0].processes[0].cpu == 11)
    #expect(groups[0].processes[0].activity == "Port 3000")
    #expect(groups[0].processes[0].matches("Worker"))
    #expect(groups[1].processes[0].protection == nil)
}

@Test func noIdleInferenceOrUnsafeSelection() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 1), parent: 0, name: "zsh", project: a),
        2: Reading(id: .init(2, 2), parent: 1, name: "codex", cpu: 0),
        3: Reading(id: .init(3, 3), parent: 2, name: "node", cpu: 0, project: b),
        4: Reading(id: .init(4, 4), parent: 0, name: "postgres")
    ])
    let groups = forest.projects()
    for project in groups {
        #expect(project.processes.first?.protection == (project.id == .tools ? .uncertain : .agent))
        #expect(project.availableSelection(Set(project.processes.map(\.id))).isEmpty)
    }
}

@Test func reusedPid() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 100), parent: 0, name: "codex", project: a),
        2: Reading(id: .init(2, 50), parent: 1, name: "node", project: a)
    ])
    let project = forest.projects()[0]
    #expect(project.processes.count == 2)
    #expect(project.availableSelection([.init(2, 5)]).isEmpty)
    #expect(project.availableSelection([.init(2, 50)]).count == 1)
}

@Test func countersAndFolders() {
    let now = Counter(time: 100, cpu: 170)
    #expect(now.percent(since: nil) == nil)
    #expect(now.percent(since: Counter(time: 50, cpu: 95)) == 150)
    #expect(now.percent(since: Counter(time: 50, cpu: 200)) == nil)
    var locator = ProjectLocator(home: "/Users/example")
    #expect(locator.project(at: "/Users/example/Dev/a/web") == a)
    #expect(locator.project(at: "/Users/example/Dev") == nil)
    #expect(locator.project(at: "/Users/example/Downloads/test") == nil)
    #expect(locator.project(at: "/Users/other/Dev/b") == nil)
    // An agent session makes a folder that is no project its place, and the answer for other tools there stays the same.
    #expect(locator.project(at: "/Users/example/Dev", session: true) == .project("/Users/example/Dev"))
    #expect(locator.project(at: "/Users/example/Clients/notes", session: true) == .project("/Users/example/Clients/notes"))
    #expect(locator.project(at: "/Users/example/Clients/notes") == nil)
    #expect(locator.project(at: "/Users/example/Dev/a/web", session: true) == a)
    #expect(locator.project(at: "/Users/example", session: true) == nil)
    #expect(locator.project(at: "/Users/example/Library/Application Support/Stasis/Scout", session: true) == nil)
    #expect(locator.project(at: "/", session: true) == nil)
}

@Test func leftoversJoinTheProjectOfTheSessionThatStartedThem() async throws {
    // A session's record in a data folder of its own, saying it ran in a project.
    let data = FileManager.default.temporaryDirectory.appendingPathComponent("stasis-origin-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: data) }
    let session = UUID(), project = NSHomeDirectory() + "/Dev/stasis-origin-test"
    let saved = data.appendingPathComponent("projects/-origin-test")
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
    try (#"{"type":"user","cwd":"\#(project)"}"# + "\n").write(to: saved.appendingPathComponent(session.uuidString.lowercased() + ".jsonl"),
                                                                 atomically: true, encoding: .utf8)
    // Two things left running in a temporary folder after their shell has gone. One was started by that session.
    func leave() throws -> Int32 {
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "sleep 30 >/dev/null 2>&1 & echo $!"]
        shell.currentDirectoryURL = data
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
    let named = try leave(), plain = try leave()
    defer { kill(named, SIGTERM); kill(plain, SIGTERM) }
    try await Task.sleep(for: .milliseconds(200))
    // macOS hides the environment of its own programs, sleep among them, so the test says what it would hold.
    let monitor = Monitor(starter: { [path = data.path] pid in pid == named ? (session, path) : nil })
    for _ in 0..<2 {
        // The second sample answers from what the first one learned.
        let groups = await monitor.sample().projects
        func home(_ pid: Int32) -> Group? { groups.first { $0.processes.contains { $0.contains(pid: pid) } }?.id }
        #expect(home(named) == .project(project))
        #expect(home(plain) == .other)
    }
}

@Test func helpersStayWithTheirApp() {
    let chat = "/Applications/ChatGPT.app/Contents", codex = "/Applications/Codex.app/Contents"
    let forest = ProcessForest(records: [
        // The app is not named like a tool, and its helpers are.
        1: Reading(id: .init(1, 1), parent: 0, name: "ChatGPT", path: chat + "/MacOS/ChatGPT", bytes: 10),
        2: Reading(id: .init(2, 2), parent: 1, name: "Codex (Renderer)", path: chat + "/Frameworks/Codex (Renderer).app/Contents/MacOS/Codex (Renderer)", bytes: 20),
        3: Reading(id: .init(3, 3), parent: 2, name: "codex", path: chat + "/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", bytes: 30),
        4: Reading(id: .init(4, 4), parent: 3, name: "zsh", path: "/bin/zsh", bytes: 5),
        // The same helper in a project belongs to the project.
        5: Reading(id: .init(5, 5), parent: 2, name: "codex", path: chat + "/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", bytes: 7, project: a),
        // An app that is itself a tool keeps its helpers in Dev tools.
        6: Reading(id: .init(6, 6), parent: 0, name: "Codex", path: codex + "/MacOS/Codex", bytes: 3),
        7: Reading(id: .init(7, 7), parent: 6, name: "Codex Helper", path: codex + "/Frameworks/Codex Helper.app/Contents/MacOS/Codex Helper", bytes: 4),
        // A helper started by another app has no app of its own above it.
        8: Reading(id: .init(8, 8), parent: 0, name: "Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", bytes: 2),
        9: Reading(id: .init(9, 9), parent: 8, name: "chrome-native-host", path: "/Applications/Claude.app/Contents/Helpers/chrome-native-host", bytes: 1),
        // A tool the app starts itself goes with the app, and so does what that tool starts.
        10: Reading(id: .init(10, 10), parent: 2, name: "node", path: "/Users/example/.local/bin/node", bytes: 100),
        11: Reading(id: .init(11, 11), parent: 10, name: "node", path: "/Users/example/.local/bin/node", bytes: 200),
        // One started from a shell inside the app is on its own, as in a terminal.
        12: Reading(id: .init(12, 12), parent: 1, name: "zsh", path: "/bin/zsh", bytes: 6),
        13: Reading(id: .init(13, 13), parent: 12, name: "node", path: "/Users/example/.local/bin/node", bytes: 400)
    ])
    let groups = Dictionary(uniqueKeysWithValues: forest.projects().map { ($0.id, $0) })
    #expect(groups[.apps]?.processes.map(\.id.pid) == [1, 8])
    #expect(groups[.apps]?.bytes == 373)
    #expect(groups[.apps]?.processes.first?.protection == .agent)
    #expect(groups[a]?.processes.map(\.id.pid) == [5])
    #expect(groups[.tools]?.processes.map(\.id.pid) == [13, 6, 9])
    #expect(groups[.tools]?.bytes == 408)
}

@Test func ownProcessIsObservable() async throws {
    let monitor = Monitor()
    let first = await monitor.sample()
    let second = await monitor.sample()
    func findSelf(_ nodes: [ProcessNode]) -> ProcessNode? {
        for node in nodes {
            if node.id.pid == getpid() { return node }
            if let found = findSelf(node.children) { return found }
        }
        return nil
    }
    let observed = try #require(findSelf(second.projects.flatMap(\.processes)))
    #expect(observed.bytes > 0)
    #expect(observed.cpu != nil)
    #expect(first.total > 0)
    #expect(second.used != nil)
}

@Test func chromeSwitchesAreBounded() {
    func role(_ args: [String]) -> ChromeRole {
        let data = withUnsafeBytes(of: Int32(args.count + 1)) { Array($0) }
            + Array((["helper", "", "helper"] + args + ["--extension-process", ""]).joined(separator: "\0").utf8)
        return data.withUnsafeBytes { ChromeRole.parse($0, fallback: .other) }
    }
    #expect(role(["--type=renderer"]) == .renderer)
    #expect(role(["--type=renderer", "--extension-process"]) == .extensions)
    #expect(role(["--type=gpu-process"]) == .gpu)
    #expect(role(["--type=utility"]) == .utility)
    #expect(role(["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]) == .network)
    #expect(role([]) == .other)
}

@Test func separateChromeInstances() {
    let path = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 1), parent: 0, name: "Google Chrome", path: path.replacingOccurrences(of: ".app/", with: ".app.bundle/"), bytes: 10, cpu: 1),
        2: Reading(id: .init(2, 2), parent: 1, name: "helper", bytes: 20, cpu: 2, chromeRole: .renderer),
        3: Reading(id: .init(3, 3), parent: 1, name: "helper", bytes: 30, cpu: 3, chromeRole: .renderer),
        4: Reading(id: .init(4, 4), parent: 1, name: "helper", bytes: 5, cpu: 1, chromeRole: .gpu),
        5: Reading(id: .init(5, 5), parent: 0, name: "Google Chrome", path: path, bytes: 3),
        6: Reading(id: .init(6, 6), parent: 5, name: "helper", bytes: 2, chromeRole: .utility)
    ])
    #expect(forest.projects().map(\.id) == [.apps])
    let roots = forest.projects()[0].processes
    #expect(roots.map(\.bytes) == [65, 5])
    #expect(roots[0].cpu == 7)
    let sections = roots[0].chromeSections
    #expect(sections.map(\.id) == [.renderer, .gpu])
    #expect(sections[0].members.map(\.id.pid) == [3, 2])
    #expect(sections[0].bytes == 50)
    #expect(sections[0].cpu == 5)
    #expect(roots[1].chromeSections.first?.cpu == nil)
    #expect(roots[0].matches("renderers"))
}

@Test func liveChromeAccounting() async {
    let snapshot = await Monitor().sample()
    for browser in snapshot.projects.flatMap(\.processes).filter(\.isChrome) {
        let sections = browser.chromeSections
        #expect(sections.flatMap(\.members).count == browser.children.count)
        #expect(sections.reduce(UInt64(0)) { $0 + $1.bytes } <= browser.bytes)
        for section in sections {
            print(section.id.rawValue, section.members.count)
        }
    }
}
