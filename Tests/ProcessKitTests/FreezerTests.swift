import Foundation
import Testing
@testable import ProcessKit

@Test func shellLinesSurviveQuoting() throws {
    #expect(Shell.line(["npm run dev", "", ""]) == "npm run dev")
    #expect(Shell.line(["node", "it's here.js", "", "$HOME;x"]) == "node 'it'\\''s here.js' '' '$HOME;x'")
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-fc", Shell.line(["printf", "%s|", "it's", "", "$HOME;`x`", "a\nb"])]
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    #expect(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "it's||$HOME;`x`|a\nb|")
}

@Test func resumeKeepsOnlySafeOptions() {
    #expect(AgentSession.kept(["claude", "--model", "opus", "--settings", "{}", "--permission-mode=plan", "--", "--model", "x"])
        == ["--model", "opus", "--permission-mode=plan"])
}

@Test func freezerFileRoundTrips() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "freezer.json")
    let store = FreezerStore(url: url)
    #expect(try store.load().isEmpty)
    let item = Frozen(title: "API", directory: "/tmp/a b", command: "npm run dev", note: "port 3000",
                      bytes: 42, process: ProcessID(9, .max), at: Date(timeIntervalSince1970: 10))
    try store.save([item])
    #expect(try store.load() == [item])
    #expect(item.line == "cd '/tmp/a b' && npm run dev")
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    try Data("broken".utf8).write(to: url)
    #expect(throws: (any Error).self) { try store.load() }
}

@Test func onlyIdleSavedSessionsFreeze() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let thread = UUID()
    let saved = folder.appending(path: "projects/-work-my-app")
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
    try Data().write(to: saved.appending(path: thread.uuidString.lowercased() + ".jsonl"))
    func block(status: String, cwd: String) -> String? {
        let info = AgentProbe.ClaudeMetadata(pid: 9, sessionId: thread, procStart: "", cwd: cwd,
                                             name: "Fix login", status: status, statusUpdatedAt: 1000)
        var session = AgentSession(id: .init(process: .init(9, 9), thread: thread), agent: "Claude Code",
                                   project: "", shared: false, workerOnly: false)
        session.claude = ClaudeState(info, folder: folder.path, home: "/nowhere")
        #expect(session.title == "Fix login")
        return session.freezeBlock
    }
    #expect(block(status: "idle", cwd: "/work/my.app") == nil)
    #expect(block(status: "busy", cwd: "/work/my.app") == "Working")
    #expect(block(status: "idle", cwd: "/elsewhere") == "No saved conversation")
}

@Test func readsTheCommandAndFolderOfAProcess() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["61"]
    process.environment = ["CLAUDE_CONFIG_DIR": "/tmp/some folder"]
    try process.run()
    defer { process.terminate() }
    #expect(AgentProbe.arguments(process.processIdentifier)?.last == "61")
}

@Test func onlyPlainCommandsFreeze() {
    func can(_ name: String, _ path: String, children: [ProcessNode] = []) -> Bool {
        ProcessNode(id: .init(1, 1), name: name, path: path, directory: "/work", bytes: 0, cpu: nil,
                    activity: "", children: children).freezable
    }
    #expect(can("Node.js", "/opt/homebrew/bin/node"))
    #expect(can("Python", "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"))
    #expect(!can("Helper", "/Applications/Some.app/Contents/Frameworks/Some.framework/Versions/A/Helpers/Helper.app/Contents/MacOS/Helper"))
    #expect(!can("Notes", "/Applications/Notes.app/Contents/MacOS/Notes"))
    #expect(!can("zsh", "/bin/zsh"))
    let agent = ProcessNode(id: .init(2, 2), name: "Claude", path: "/bin/claude", bytes: 0, cpu: nil, activity: "")
    #expect(!can("node", "/opt/homebrew/bin/node", children: [agent]))
}

@Test func conversationSurvivesCleanup() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? files.removeItem(at: base) }
    let thread = UUID()
    let original = base.appending(path: "projects/-work/\(thread.uuidString.lowercased()).jsonl")
    let results = original.deletingPathExtension()
    try files.createDirectory(at: results, withIntermediateDirectories: true)
    try Data("first".utf8).write(to: original)
    try Data("big".utf8).write(to: results.appending(path: "result.txt"))
    let store = FreezerStore(url: base.appending(path: "stasis/freezer.json"))
    let item = Frozen(title: "a", directory: "/work", command: "x", bytes: 0, thread: thread,
                      transcript: original.path, process: .init(1, 1))
    #expect(throws: (any Error).self) {
        try store.backUp(Frozen(title: "b", directory: "/", command: "x", bytes: 0, thread: thread,
                                transcript: base.path + "/missing.jsonl", process: .init(1, 1)))
    }
    try store.backUp(item)
    try Data("first last".utf8).write(to: original)
    try store.backUp(item)
    #expect(store.hasCopy(item))
    // An original that is still there wins.
    try Data("newer".utf8).write(to: original)
    try store.restore(item)
    #expect(try String(contentsOf: original, encoding: .utf8) == "newer")
    try files.removeItem(at: original)
    try files.removeItem(at: results)
    try store.restore(item)
    #expect(try String(contentsOf: original, encoding: .utf8) == "first last")
    #expect(try String(contentsOf: results.appending(path: "result.txt"), encoding: .utf8) == "big")
    let touched = try #require(try files.attributesOfItem(atPath: original.path)[.modificationDate] as? Date)
    #expect(abs(touched.timeIntervalSinceNow) < 60)
    store.deleteCopy(item)
    #expect(!store.hasCopy(item))
}

@Test func shadowsGroupByTheirProject() throws {
    func shadow(_ directory: String, project: String? = nil) -> Frozen {
        Frozen(title: "x", directory: directory, command: "true", bytes: 1, project: project, process: ProcessID(9, 9))
    }
    let running = ["/work/app", "/work/app/packages/web", "/work/other"]
    // The folder recorded when it rested wins, even when that project is no longer running.
    #expect(shadow("/work/gone/src", project: "/work/gone").home(among: running) == "/work/gone")
    // Older records have none, so the deepest running project that holds the folder is used.
    #expect(shadow("/work/app/packages/web/src").home(among: running) == "/work/app/packages/web")
    #expect(shadow("/work/app").home(among: running) == "/work/app")
    #expect(shadow("/work/application").home(among: running) == "/work/application")
    #expect(shadow("/elsewhere").home(among: []) == "/elsewhere")
}

@Test func recordsFromBeforeProjectsStillLoad() throws {
    let old = """
    [{"bytes":42,"command":"npm run dev","directory":"/tmp/a","frozen":10,"id":"7B0F3D0E-3C0B-4E0B-9B1D-2B6E3B7A9C11",
      "note":"","pid":9,"start":7,"title":"API"}]
    """
    let item = try #require(try JSONDecoder().decode([Frozen].self, from: Data(old.utf8)).first)
    #expect(item.project == nil && item.thread == nil && item.resumed == nil)
    #expect(item.home(among: ["/tmp"]) == "/tmp")
    // Records from before apps and windows could rest are commands or conversations.
    #expect(item.kind == .command && item.app == nil && item.pages == nil)
}

@Test func appsAndWindowsRestAsShadowsOfTheirOwn() throws {
    let chrome = "/Applications/Google Chrome.app"
    let app = Frozen(app: "/Applications/Notes.app", title: "Notes", bytes: 5, process: ProcessID(4, 4))
    let pages = [Frozen.Page(url: "https://example.org/a?b=c#d", title: "A", pinned: true),
                 Frozen.Page(url: "chrome://settings/", title: "Settings")]
    let window = Frozen(window: "A", app: chrome, pages: pages, showing: 1, profile: "p-1", note: "taxes", bytes: 9,
                        process: ProcessID(7, 7))
    let other = Frozen(window: "B", app: chrome, pages: [], showing: nil, profile: "p-1", bytes: 0, process: ProcessID(7, 7))
    #expect(app.kind == .app && window.kind == .window)
    // An app stands by itself, whatever is running. Each window is its own group, even two from one browser.
    #expect(app.home(among: ["/Applications"]) == "/Applications/Notes.app")
    #expect(window.home(among: []) != other.home(among: []) && window.home(among: []) == window.home(among: [chrome]))
    #expect(pages.map(\.host) == ["example.org", "settings"])
    // Everything needed to open the window again survives the file.
    let stored = try JSONDecoder().decode([Frozen].self, from: JSONEncoder().encode([app, window]))
    #expect(stored == [app, window])
    #expect(stored[1].pages == pages && stored[1].showing == 1 && stored[1].profile == "p-1" && stored[1].app == chrome)
    #expect(stored[0].pages == nil && stored[0].thread == nil && stored[0].command.isEmpty)
    // Site icons are kept with the window, and a record from before they were kept still opens.
    let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    let marked = Frozen(window: "A", app: chrome, pages: [Frozen.Page(url: "https://example.org/", title: "A", icon: "k1")], showing: 0,
                        profile: "p-1", icons: ["k1": png], bytes: 9, process: ProcessID(7, 7))
    let kept = try JSONDecoder().decode([Frozen].self, from: JSONEncoder().encode([marked]))
    #expect(kept == [marked] && kept[0].icons == ["k1": png] && kept[0].pages?.first?.icon == "k1")
    #expect(stored[1].icons == nil && stored[1].pages?.first?.icon == nil)
    let old = #"[{"id":"\#(UUID().uuidString)","title":"A","directory":"","command":"","note":"","frozen":0,"bytes":1,"pid":7,"start":7,"app":"\#(chrome)","pages":[{"url":"https://example.org/","title":"A","pinned":false}],"showing":0,"profile":"p-1"}]"#
    let before = try JSONDecoder().decode([Frozen].self, from: Data(old.utf8))
    #expect(before[0].kind == .window && before[0].icons == nil && before[0].pages?.first?.icon == nil)
    // A window that closes when it rests is built again from the file alone: where it sat on screen and the
    // folder of its profile are kept with its pages, and through the file on disk as much as in memory.
    let sat = Frozen.Place(left: -1200, top: 40, width: 1400, height: 900, state: "maximized")
    let grouped = [Frozen.Page(url: "https://example.org/a", title: "A", group: 12), Frozen.Page(url: "https://example.org/b", title: "B")]
    let band = Frozen.TabGroup(id: 12, title: "Work", color: "blue", collapsed: true)
    let banded = Frozen(window: "A", app: chrome, pages: grouped, showing: 0, profile: "p-1", groups: [band], bytes: 9, process: ProcessID(7, 7))
    let again = try JSONDecoder().decode([Frozen].self, from: JSONEncoder().encode([banded]))
    #expect(again == [banded] && again[0].groups == [band] && again[0].pages?.map(\.group) == [12, nil])
    #expect(before[0].groups == nil && before[0].pages?.first?.group == nil)
    let closed = Frozen(window: "A", app: chrome, pages: pages, showing: 1, profile: "p-1", place: sat, folder: "Profile 3",
                        bytes: 9, process: ProcessID(7, 7))
    let url = FileManager.default.temporaryDirectory.appending(path: "closed-\(UUID().uuidString)/freezer.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = FreezerStore(url: url)
    try store.save([closed])
    let back = try store.load()
    #expect(back == [closed] && back[0].place == sat && back[0].folder == "Profile 3" && back[0].seat == nil && back[0].pages == pages)
    #expect(before[0].place == nil && before[0].folder == nil)
}
