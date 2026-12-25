import Foundation
import Testing
@testable import ProcessKit

@Test func rendererIDComesOnlyFromArguments() {
    func identity(_ args: [String], environment: [String] = []) -> ChromeIdentity {
        let data = withUnsafeBytes(of: Int32(args.count + 1)) { Array($0) }
            + Array((["helper", "", "helper"] + args + environment + [""]).joined(separator: "\0").utf8)
        return data.withUnsafeBytes { ChromeRole.identify($0, fallback: .other) }
    }
    #expect(identity(["--type=renderer", "--renderer-client-id=71784"]) == ChromeIdentity(role: .renderer, client: 71784))
    #expect(identity(["--type=renderer", "--renderer-client-id=22", "--extension-process"]) == ChromeIdentity(role: .extensions, client: 22))
    #expect(identity(["--type=renderer"], environment: ["--renderer-client-id=9"]).client == nil)
    #expect(identity(["--type=renderer", "--renderer-client-id=12x"]).client == nil)
    #expect(identity(["--type=renderer", "--renderer-client-id=99999999999"]).client == nil)
    #expect(identity(["--type=gpu-process"]) == ChromeIdentity(role: .gpu, client: nil))
}

@Test func utilityProcessesAreNamedAfterTheirService() {
    func identity(_ args: [String]) -> ChromeIdentity {
        let data = withUnsafeBytes(of: Int32(args.count + 1)) { Array($0) }
            + Array((["helper", "", "helper"] + args + [""]).joined(separator: "\0").utf8)
        return data.withUnsafeBytes { ChromeRole.identify($0, fallback: .other) }
    }
    #expect(identity(["--type=utility", "--utility-sub-type=tracing.mojom.TracingService"])
        == ChromeIdentity(role: .utility, client: nil, service: "Tracing service"))
    #expect(identity(["--type=utility", "--utility-sub-type=network.mojom.NetworkService"])
        == ChromeIdentity(role: .network, client: nil, service: "Network service"))
    #expect(ChromeRole.serviceLabel("mac_notifications.mojom.MacNotificationProvider".utf8) == "Mac notification provider")
    #expect(ChromeRole.serviceLabel("media.mojom.CDMService".utf8) == "CDM service")
    // Only a short plain name is kept, and only for utility processes.
    #expect(ChromeRole.serviceLabel("x.mojom.Bad Name/../secret".utf8) == nil)
    #expect(ChromeRole.serviceLabel(String(repeating: "A", count: 49).utf8) == nil)
    #expect(identity(["--type=utility", "--utility-sub-type="]).service == nil)
    #expect(identity(["--type=renderer", "--utility-sub-type=audio.mojom.AudioService"]).service == nil)
}

private typealias JSON = [String: Any]

private func tab(_ id: Int, _ title: String, host: String = "example.org", window: Int = 7, active: Bool = false,
                 discarded: Bool = false, _ procs: [JSON] = []) -> JSON {
    ["id": id, "window": window, "index": 0, "title": title, "host": host, "active": active, "pinned": false,
     "audible": false, "discarded": discarded, "frozen": false, "lastAccessed": 0, "procs": procs]
}

private func process(_ id: Int, _ kind: String = "main", _ hosts: [String] = []) -> JSON {
    ["id": id, "kind": kind, "hosts": hosts]
}

private func report(_ session: String, _ tabs: [JSON]) throws -> TabReport {
    try JSONDecoder().decode(TabReport.self, from: JSONSerialization.data(withJSONObject: ["session": session, "tabs": tabs]))
}

private func renderer(_ pid: Int32, _ bytes: UInt64, client: Int32?, role: ChromeRole = .renderer) -> ProcessNode {
    ProcessNode(id: ProcessID(pid, UInt64(pid)), name: "Renderer", bytes: bytes, cpu: 1, activity: "",
                chromeRole: role, chromeClient: client)
}

@Test func tabsJoinRenderersWithoutSplittingMemory() throws {
    let browser = ProcessNode(id: ProcessID(1, 1), name: "Google Chrome", bytes: 1_000, cpu: nil, activity: "", children: [
        renderer(10, 300, client: 9), renderer(11, 80, client: 8), renderer(12, 50, client: 10),
        renderer(13, 40, client: 6), renderer(14, 30, client: 13, role: .extensions),
        ProcessNode(id: ProcessID(15, 15), name: "GPU", bytes: 100, cpu: nil, activity: "", chromeRole: .gpu)
    ])
    let tabs = [
        tab(1, "Heavy", host: "heavy.test", active: true, [process(9)]),
        tab(2, "Light", host: "light.test", [process(8)]),
        tab(3, "Framed", host: "heavy.test", window: 9, [process(10), process(8, "frame", ["light.test"])]),
        tab(4, "Asleep", discarded: true),
        tab(5, "Gone", [process(404)])
    ]
    let memory = TabMemory(browser: browser, reports: [try report("a", tabs)])
    #expect(memory.rows.map(\.node.id.pid) == [10, 11, 12])
    #expect(memory.rows[0].title == "Heavy")
    #expect(memory.rows[0].detail == "heavy.test · Active")
    #expect(memory.rows[1].title == "Light")
    #expect(memory.rows[1].shared)
    #expect(memory.rows[1].detail == "light.test · also frames in 1 other tab")
    #expect(memory.rows[2].uses.map(\.window) == [2])
    // Windows are numbered in report order and hold every tab, loaded or not.
    #expect(memory.windows.map(\.id) == [1, 2])
    #expect(memory.windows.map { $0.tabs.map(\.id) } == [[1, 2, 4, 5], [3]])
    #expect(memory.groups.first { $0.row.title == "Heavy" }?.window == 1)
    // The numbering follows Chrome's window IDs, not the order profiles happen to report in.
    let turned = TabMemory(browser: browser, reports: [try report("b", [tabs[2]]), try report("a", [tabs[0], tabs[1]])])
    #expect(turned.windows.map { $0.tabs.map(\.id) } == [[1, 2], [3]])
    #expect(turned.rows.first { $0.title == "Framed" }?.uses.map(\.window) == [2])
    // Light's renderer also draws a frame for a tab in the other window.
    #expect(memory.groups.first { $0.row.title == "Light" }?.window == nil)
    #expect(memory.unnamed.map(\.id.pid) == [13])
    #expect(memory.extensions.map(\.id.pid) == [14])
    #expect(memory.unloaded.map(\.id) == [4])
    #expect(memory.tabs == 5)
    // Every byte is counted once: named, unnamed, extensions and browser support.
    let counted = (memory.rows.map(\.node) + memory.unnamed + memory.extensions).reduce(0) { $0 + $1.bytes }
    #expect(counted + memory.support == browser.bytes)
    // Support breaks down into the browser's own share and each helper, largest first.
    #expect(memory.parts.map(\.name) == ["Browser", "GPU"] && memory.parts.map(\.bytes) == [400, 100])
    #expect(memory.parts.reduce(0) { $0 + $1.bytes } == memory.support)
    #expect(memory.rows[0].matches("heavy") && memory.rows[0].matches("10") && !memory.rows[0].matches("light"))
    #expect(memory.rows[1].matches("framed"))
}

@Test func frameRenderersOfOneTabJoinThatTab() throws {
    let browser = ProcessNode(id: ProcessID(1, 1), name: "Google Chrome", bytes: 2_000, cpu: nil, activity: "", children: [
        renderer(10, 300, client: 1), renderer(11, 250, client: 2), renderer(12, 120, client: 3),
        renderer(13, 90, client: 4), renderer(14, 60, client: 5), renderer(15, 40, client: 6), renderer(16, 10, client: 7)
    ])
    let tabs = [
        // Mail has two frame renderers of its own and one it shares with News.
        tab(1, "Mail", host: "mail.test", [process(2), process(3, "frame", ["ads.test"]), process(4, "prerender", ["next.test"]),
                                             process(5, "frame", ["login.test"])]),
        tab(2, "News", host: "news.test", [process(1), process(5, "frame", ["login.test"])]),
        // A frame renderer whose tab's own page has no renderer row stays by itself.
        tab(3, "Settings", host: "chrome:", [process(404), process(6, "frame", ["help.test"])]),
        // Two pages on one renderer, one of them with a frame renderer.
        tab(4, "Docs A", host: "docs.test", [process(7)]),
        tab(5, "Docs B", host: "docs.test", [process(7)])
    ]
    let memory = TabMemory(browser: browser, reports: [try report("a", tabs)])
    #expect(memory.rows.count == 7)
    #expect(memory.groups.map(\.row.title) == ["Mail", "News", "Embedded frames · login.test", "Embedded frames · help.test",
                                              "docs.test · 2 tabs"])
    let mail = memory.groups[0]
    #expect(mail.frames.map(\.node.id.pid) == [12, 13] && mail.bytes == 460 && mail.cpu == 3)
    #expect(mail.frames.map(\.title) == ["Embedded frames · ads.test", "Preloaded page · next.test"])
    #expect(memory.groups[1].frames.isEmpty && memory.groups[1].bytes == 300)
    // Grouping moves processes between rows. It never counts one twice or drops one.
    #expect(memory.groups.reduce(0) { $0 + $1.bytes } == memory.rows.reduce(0) { $0 + $1.node.bytes })
    #expect(Set(memory.groups.flatMap { [$0.row.id] + $0.frames.map(\.id) }).count == 7)
    #expect(mail.matches("ads") && mail.matches("12") && !memory.groups[1].matches("ads"))
}

@Test func sharedAndFrameOnlyRenderersAreLabelled() throws {
    let browser = ProcessNode(id: ProcessID(1, 1), name: "Google Chrome", bytes: 500, cpu: nil, activity: "", children: [
        renderer(10, 200, client: 3), renderer(11, 90, client: 4), renderer(12, 20, client: 5)
    ])
    let older = try report("old", [tab(1, "Stale title", host: "docs.test", [process(3)])])
    let newer = try report("new", [
        tab(1, "Doc one", host: "docs.test", [process(3), process(4, "frame", ["ads.test", "cdn.test"])]),
        tab(2, "Doc two", host: "docs.test", [process(3), process(4, "frame", ["ads.test"]), process(5, "prerender", ["next.test"])])
    ])
    let memory = TabMemory(browser: browser, reports: [older, newer])
    #expect(memory.tabs == 2)
    #expect(memory.rows[0].title == "docs.test · 2 tabs")
    #expect(memory.rows[0].pages.map(\.tab.title) == ["Doc one", "Doc two"])
    #expect(memory.rows[1].title == "Embedded frames · ads.test +1")
    #expect(memory.rows[1].detail == "in 2 tabs")
    #expect(memory.rows[2].title == "Preloaded page · next.test")
    #expect(memory.rows[2].detail == "in Doc two")
    #expect(!TabMemory(browser: browser, reports: []).connected)
}

@Test func windowBytesCountOnlyRenderersThatServeOneWindow() throws {
    let browser = ProcessNode(id: ProcessID(1, 1), name: "Google Chrome", bytes: 2_000, cpu: nil, activity: "", children: [
        renderer(10, 300, client: 1), renderer(11, 70, client: 2), renderer(12, 20, client: 3),
        renderer(13, 200, client: 4), renderer(14, 500, client: 5), renderer(15, 9, client: 6)
    ])
    let tabs = [
        // Window 7: a page with a frame renderer of its own, and a second page.
        tab(1, "Own", window: 7, [process(1), process(3, "frame")]),
        tab(2, "Second", window: 7, [process(2)]),
        // Window 8: one page.
        tab(3, "Alone", window: 8, [process(4)]),
        // A renderer that serves pages in windows 8 and 9 belongs to neither.
        tab(4, "Shared A", window: 8, [process(5)]),
        tab(5, "Shared B", window: 9, [process(5)]),
        // Window 10: only unloaded tabs.
        tab(6, "Asleep", window: 10, discarded: true)
    ]
    let memory = TabMemory(browser: browser, reports: [try report("a", tabs)])
    #expect(memory.windows.map(\.chromeID) == [7, 8, 9, 10])
    #expect(memory.windows.map { memory.bytes(in: $0) } == [390, 200, 0, 0])
    // The same answer the groups give when asked one by one.
    for window in memory.windows {
        #expect(memory.bytes(in: window) == memory.groups.filter { $0.window == window.id }.reduce(0) { $0 + $1.bytes })
    }
}
