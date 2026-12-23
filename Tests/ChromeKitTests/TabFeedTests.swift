import Foundation
import Testing
import ProcessKit
@testable import ChromeKit

private func message(_ session: String, tab: Int) -> Data {
    Data(#"{"session":"\#(session)","tabs":[{"id":\#(tab),"window":1,"index":0,"title":"T","host":"a.test","active":true,"pinned":false,"audible":false,"discarded":false,"frozen":false,"lastAccessed":0,"procs":[{"id":5,"kind":"main","hosts":[]}]}]}"#.utf8)
}

/// A report from an extension that can unload, listing tab IDs as loaded or discarded.
private func profile(_ session: String, loaded: [Int] = [], discarded: [Int] = [], acts: Bool = true,
                     icons: String = "{}") -> Data {
    let tabs = (loaded.map { ($0, false) } + discarded.map { ($0, true) }).map { id, gone in
        #"{"id":\#(id),"window":1,"index":0,"title":"T","host":"a.test","active":false,"pinned":false,"audible":false,"discarded":\#(gone),"frozen":false,"lastAccessed":0,"icon":"k\#(id)","procs":[]}"#
    }
    return Data(#"{"session":"\#(session)"\#(acts ? #","version":2"# : ""),"icons":\#(icons),"tabs":[\#(tabs.joined(separator: ","))]}"#.utf8)
}

@MainActor @Test func unloadRequestsGoOnceToTheProfileThatOwnsTheTab() {
    let feed = TabFeed()
    feed.live = true
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1, 2])).data == Data("2000".utf8))
    _ = feed.receive(browser: 40, data: profile("b", loaded: [3]))
    _ = feed.receive(browser: 40, data: profile("old", loaded: [4], acts: false))
    // Unknown tabs, another browser's tabs and profiles that cannot unload are left alone.
    #expect(feed.unload(tabs: [2, 3, 4, 99], browser: 40) == [2, 3])
    #expect(feed.unload(tabs: [1], browser: 41).isEmpty)
    #expect(feed.unloading(browser: 40) == [2, 3])
    // Each profile is asked only for its own tabs, on its next report.
    let asked = feed.receive(browser: 40, data: profile("a", loaded: [1, 2]))
    #expect(asked.unload == [2] && asked.data == Data("2000\n{\"unload\":[2]}".utf8))
    #expect(feed.receive(browser: 40, data: profile("old", loaded: [4], acts: false)).unload.isEmpty)
    // The following report answers the request, which is not repeated.
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], discarded: [2])).unload.isEmpty)
    #expect(feed.unloading(browser: 40) == [3] && feed.kept(browser: 40).isEmpty)
    // Chrome may keep a tab. That is shown until the tab goes or is asked again.
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [3])).unload == [3])
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [3])).unload.isEmpty)
    #expect(feed.unloading(browser: 40).isEmpty && feed.kept(browser: 40) == [3])
    #expect(feed.unload(tabs: [3], browser: 40) == [3] && feed.kept(browser: 40).isEmpty)
}

@MainActor @Test func showGoesOnceToTheOwningProfileAndIconsAreKeptApart() throws {
    let feed = TabFeed()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    let icons = #"{"k1":"\#(png.base64EncodedString())","bad":"\#(Data("<svg/>".utf8).base64EncodedString())","junk":"***"}"#
    _ = feed.receive(browser: 40, data: profile("a", loaded: [1], discarded: [2], icons: icons))
    _ = feed.receive(browser: 40, data: profile("old", loaded: [4], acts: false))
    // Only PNG data is kept, and reports handed on no longer carry it.
    #expect(feed.icon("k1") == png && feed.icon("bad") == nil && feed.icon("junk") == nil && feed.icon(nil) == nil)
    #expect(feed.reports(browser: 40).allSatisfy { $0.icons == nil })
    #expect(feed.reports(browser: 40).first { $0.session == "a" }?.tabs.first?.icon == "k1")
    // An unloaded tab can be shown. Unknown tabs and older extensions cannot.
    #expect(!feed.show(tab: 99, browser: 40) && !feed.show(tab: 4, browser: 40) && !feed.show(tab: 2, browser: 41))
    #expect(feed.show(tab: 1, browser: 40) && feed.show(tab: 2, browser: 40))
    let asked = feed.receive(browser: 40, data: profile("a", loaded: [1], discarded: [2]))
    #expect(asked.show == 2 && asked.unload.isEmpty && asked.data == Data("15000\n{\"show\":2}".utf8))
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1, 2])).show == nil)
    feed.unload(tabs: [1], browser: 40)
    feed.show(tab: 2, browser: 40)
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1, 2])).data == Data("15000\n{\"unload\":[1],\"show\":2}".utf8))
}

@MainActor @Test func feedSetsThePaceAndForgetsSilentSenders() {
    let feed = TabFeed()
    let start = Date(timeIntervalSince1970: 1_000)
    #expect(feed.receive(browser: 40, data: message("a", tab: 1), now: start).wait == 15_000)
    feed.live = true
    #expect(feed.receive(browser: 40, data: message("b", tab: 2), now: start.addingTimeInterval(1)).wait == 2_000)
    #expect(feed.receive(browser: 41, data: Data("{}".utf8), now: start).wait == 2_000)
    #expect(feed.receive(browser: 0, data: message("c", tab: 3), now: start).wait == 2_000)
    #expect(feed.browsers(now: start.addingTimeInterval(2)) == [40])
    #expect(feed.reports(browser: 40, now: start.addingTimeInterval(2)).map(\.session) == ["a", "b"])
    // A sender is current for three of its own intervals. The live one lapses first.
    #expect(feed.reports(browser: 40, now: start.addingTimeInterval(10)).map(\.session) == ["a"])
    #expect(feed.reports(browser: 40, now: start.addingTimeInterval(60)).isEmpty)
    // A replacement report from the same profile supersedes its last one.
    _ = feed.receive(browser: 40, data: message("b", tab: 9), now: start.addingTimeInterval(61))
    #expect(feed.reports(browser: 40, now: start.addingTimeInterval(61)).flatMap(\.tabs).map(\.id) == [9])
}

@MainActor @Test func stdioHelperReadsCurrentReportsFromTheApp() async throws {
    let name = "local.stasis.tabmap.test.\(getpid())"
    #expect(TabFeed.current(name: name) == nil)
    let feed = TabFeed()
    #expect(feed.start(name: name))
    defer { feed.stop() }
    _ = feed.receive(browser: 40, data: message("a", tab: 1))
    // The request blocks its caller, so it must not run on the main actor that answers it.
    let reports = try #require(await Task.detached { TabFeed.current(name: name) }.value)
    #expect(reports.keys.sorted() == [40])
    #expect(reports[40]?.first?.tabs.first?.procs == [try JSONDecoder().decode(
        TabReport.Process.self, from: Data(#"{"id":5,"kind":"main","hosts":[]}"#.utf8))])
}

// Run through scripts/check-tab-map.mjs, which starts a disposable Chrome with
// the real extension and helper pointed at a private port name.
@MainActor @Test func disposableChromeNamesItsRenderers() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let name = environment["STASIS_TABMAP_PORT"], let ready = environment["STASIS_TABMAP_READY"] else { return }
    let feed = TabFeed()
    feed.live = true
    #expect(feed.start(name: name))
    defer { feed.stop() }
    try Data().write(to: URL(filePath: ready))
    func find(_ nodes: [ProcessNode], _ pid: Int32) -> ProcessNode? {
        for node in nodes {
            if node.id.pid == pid { return node }
            if let found = find(node.children, pid) { return found }
        }
        return nil
    }
    let monitor = Monitor()
    var memory: TabMemory?
    for _ in 0..<90 {
        try await Task.sleep(for: .seconds(1))
        guard let pid = feed.browsers().first else { continue }
        let snapshot = await monitor.sample()
        guard let browser = find(snapshot.projects.flatMap(\.processes), pid) else { continue }
        let joined = TabMemory(browser: browser, reports: feed.reports(browser: pid))
        memory = joined
        if joined.rows.first?.title == "heavy", joined.rows[0].node.bytes > 250 << 20, !joined.unloaded.isEmpty { break }
    }
    let result = try #require(memory)
    let heavy = try #require(result.rows.first)
    #expect(heavy.title == "heavy" && heavy.node.bytes > 250 << 20)
    #expect(heavy.pages.count == 1)
    // The framed tab embeds the light site, which runs in the light tab's renderer.
    let framed = try #require(result.rows.first { $0.title == "framed" })
    let light = try #require(result.rows.first { $0.pages.contains { $0.tab.title == "light" } })
    #expect(light.node.id != framed.node.id && light.node.bytes < 100 << 20)
    #expect(light.uses.contains { !$0.main && $0.tab.title == "framed" })
    #expect(result.unloaded.map(\.title) == ["asleep"])
    #expect(!result.extensions.isEmpty)

    // Unloading the heavy tab keeps the tab and ends its renderer.
    let pid = try #require(feed.browsers().first)
    let tab = heavy.pages[0].tab
    #expect(result.unloadable.contains(tab.id) && !result.outdated)
    // The light page declares an icon. Chrome's stored copy arrives as a PNG.
    let lightIcon = try #require(light.pages.first { $0.tab.title == "light" }?.tab.icon)
    #expect(feed.icon(lightIcon)?.starts(with: Data([0x89, 0x50, 0x4E, 0x47])) == true)
    #expect(feed.unload(tabs: [tab.id], browser: pid) == [tab.id])
    var after = result
    for _ in 0..<20 {
        try await Task.sleep(for: .seconds(1))
        let snapshot = await monitor.sample()
        guard let browser = find(snapshot.projects.flatMap(\.processes), pid) else { continue }
        after = TabMemory(browser: browser, reports: feed.reports(browser: pid))
        if after.unloaded.contains(where: { $0.title == "heavy" }), find(browser.children, heavy.node.id.pid) == nil { break }
    }
    #expect(Set(after.unloaded.map(\.title)) == ["asleep", "heavy"])
    #expect(after.tabs == result.tabs)
    #expect(!after.rows.contains { $0.node.id == heavy.node.id })
    #expect(feed.unloading(browser: pid).isEmpty)

    // Showing it makes it the active tab, which loads the page again.
    // Chrome can give an unloaded tab a new ID, so look it up again.
    let asleep = try #require(after.unloaded.first { $0.title == "heavy" })
    #expect(after.showable.contains(asleep.id) && feed.show(tab: asleep.id, browser: pid))
    var shown: TabReport.Tab?
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        shown = feed.reports(browser: pid).flatMap(\.tabs).first { $0.title == "heavy" && $0.active && !$0.discarded }
        if shown != nil { break }
    }
    #expect(shown != nil)
}
