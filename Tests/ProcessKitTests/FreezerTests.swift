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
