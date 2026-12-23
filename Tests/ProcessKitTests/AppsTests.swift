import Testing
import Foundation
@testable import ProcessKit

@Test func bundlesResolveToTheOutermostApp() {
    #expect("/Applications/Slack.app/Contents/MacOS/Slack".appBundle == "/Applications/Slack.app")
    #expect("/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)"
        .appBundle == "/Applications/Slack.app")
    #expect("/private/var/x/Google Chrome.app.bundle/Contents/MacOS/Google Chrome".appBundle
        == "/private/var/x/Google Chrome.app.bundle")
    #expect("/usr/libexec/trustd".appBundle == nil)
    #expect("/Users/example/Notes.application/run".appBundle == nil)
}

@Test func helpersJoinTheirApp() {
    func node(_ pid: Int32, _ path: String, bytes: UInt64, cpu: Double? = nil, children: [ProcessNode] = []) -> ProcessNode {
        ProcessNode(id: .init(pid, UInt64(pid)), name: (path as NSString).lastPathComponent, path: path,
                    bytes: bytes + children.reduce(0) { $0 + $1.bytes }, cpu: cpu, activity: "", children: children)
    }
    let slack = "/Applications/Slack.app"
    let groups = AppCatalog.groups([
        node(1, slack + "/Contents/MacOS/Slack", bytes: 100, cpu: 1, children: [
            node(2, slack + "/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper", bytes: 50)
        ]),
        // launchd starts some helpers itself, so they arrive as separate trees.
        node(3, slack + "/Contents/XPCServices/Login.xpc/Contents/MacOS/Login", bytes: 30, cpu: 2),
        node(4, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", bytes: 400),
        node(5, "/System/Applications/Notes.app/Contents/MacOS/Notes", bytes: 20),
        node(6, "/opt/tools/agent", bytes: 10)
    ])
    #expect(groups.map(\.name) == ["Dock", "Slack", "Notes", "agent"])
    #expect(groups.map(\.system) == [true, false, false, false])
    let app = groups[1]
    #expect(app.id == slack)
    #expect(app.bytes == 180)
    #expect(app.cpu == 3)
    #expect(app.count == 3)
    #expect(app.roots.map(\.id.pid) == [1, 3])
    #expect(app.main.map(\.id.pid) == [1])
    #expect(groups[3].main.isEmpty)
    #expect(groups[3].cpu == nil)
    #expect(app.roots[0].contains(pid: 2))
    #expect(!app.roots[0].contains(pid: 3))

    // Chrome runs from a signed copy while a launcher stays at the app's own path.
    let copy = "/private/var/x/code_sign_clone.a/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
    let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let merged = AppCatalog.groups([node(7, copy, bytes: 900), node(8, chrome, bytes: 2),
                                    node(9, "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary", bytes: 1)])
    #expect(merged.map(\.id) == ["/Applications/Google Chrome.app", "/Applications/Google Chrome Canary.app"])
    #expect(merged[0].main.map(\.id.pid) == [7, 8])
    #expect(merged[0].bytes == 902)
    let alone = AppCatalog.groups([node(7, copy, bytes: 900)])
    #expect(alone.map(\.name) == ["Google Chrome"])
    #expect(alone[0].main.count == 1)
}

@Test func endsOnlyTheSampledProcess() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["60"]
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let id = try #require(Reclaim.identity(of: child.processIdentifier))

    // A recycled PID has another start time, and Stasis never signals itself or its launcher.
    #expect(!Reclaim.end(ProcessID(id.pid, id.start + 1)))
    #expect(!Reclaim.end(try #require(Reclaim.identity(of: getpid()))))
    #expect(!Reclaim.end(try #require(Reclaim.identity(of: getppid()))))
    #expect(Reclaim.end(tree: ProcessNode(id: try #require(Reclaim.identity(of: getpid())), name: "self", bytes: 0, cpu: nil,
                                          activity: "", children: [ProcessNode(id: id, name: "sleep", bytes: 0, cpu: nil, activity: "")])) == 0)
    #expect(child.isRunning)

    #expect(Reclaim.end(id))
    child.waitUntilExit()
    #expect(child.terminationReason == .uncaughtSignal)
    #expect(child.terminationStatus == SIGTERM)
    #expect(!Reclaim.end(id))
}
