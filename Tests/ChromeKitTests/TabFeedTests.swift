import Foundation
import Testing
import ProcessKit
@testable import ChromeKit

private func message(_ session: String, tab: Int) -> Data {
    Data(#"{"session":"\#(session)","tabs":[{"id":\#(tab),"window":1,"index":0,"title":"T","host":"a.test","active":true,"pinned":false,"audible":false,"discarded":false,"frozen":false,"lastAccessed":0,"procs":[{"id":5,"kind":"main","hosts":[]}]}]}"#.utf8)
}

/// A report from an extension that can unload, listing tab IDs as loaded or discarded.
private func profile(_ session: String, loaded: [Int] = [], discarded: [Int] = [], acts: Bool = true,
                     icons: String = "{}", window: Int = 1, extra: String = "") -> Data {
    let tabs = (loaded.map { ($0, false) } + discarded.map { ($0, true) }).map { id, gone in
        #"{"id":\#(id),"window":\#(window),"index":0,"title":"T","host":"a.test","active":false,"pinned":false,"audible":false,"discarded":\#(gone),"frozen":false,"lastAccessed":0,"icon":"k\#(id)","procs":[]}"#
    }
    return Data(#"{"session":"\#(session)"\#(acts ? #","version":6,"profile":"p-\#(session)""# : #","version":1"#)\#(extra),"icons":\#(icons),"tabs":[\#(tabs.joined(separator: ","))]}"#.utf8)
}

@MainActor @Test func aWindowIsDescribedThenPutToSleepByTheProfileThatShowsIt() throws {
    let feed = TabFeed()
    _ = feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7))
    _ = feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8))
    _ = feed.receive(browser: 40, data: profile("old", loaded: [3], acts: false, window: 9))
    var answers = [String]()
    func note(_ name: String, _ found: TabReport.Rested?) {
        answers.append(name + ":" + (found.map { $0.tabs.map(\.url).joined(separator: ",") } ?? "nil"))
    }
    // Unknown windows, another browser's and older extensions are not asked.
    #expect(!feed.describe(window: 99, browser: 40, then: note) && !feed.describe(window: 7, browser: 41, then: note))
    let shadow = UUID()
    #expect(!feed.describe(window: 9, browser: 40, then: note) && !feed.sleep(window: 9, browser: 40, id: shadow))
    #expect(feed.describe(window: 7, browser: 40, then: note))
    // Only the profile that shows the window is asked, on its next report.
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8)).rest == nil)
    let asked = feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7))
    #expect(asked.rest == 7 && asked.data == Data("15000\n{\"rest\":7}".utf8) && answers.isEmpty)
    // The report after that carries the answer, which goes to whoever asked and is not kept.
    let rested = #","rested":{"window":7,"tabs":[{"url":"https://a.test/x?y=1","title":"X","pinned":true,"active":true}]}"#
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7, extra: rested)).rest == nil)
    #expect(answers == ["p-a:https://a.test/x?y=1"])
    // Where the window sat and its tab groups come with the answer when the extension sends them.
    let whole = try JSONDecoder().decode(TabReport.Rested.self, from: Data(#"{"window":7,"place":{"left":1,"top":2,"width":3,"height":4,"state":"normal"},"groups":[{"id":5,"title":"G","color":"red","collapsed":false}],"tabs":[{"url":"https://a.test/","title":"X","pinned":false,"active":true,"group":5}]}"#.utf8))
    #expect(whole.place == Frozen.Place(left: 1, top: 2, width: 3, height: 4) && whole.groups == [Frozen.TabGroup(id: 5, title: "G", color: "red")] && whole.tabs[0].group == 5)
    #expect(feed.reports(browser: 40).allSatisfy { $0.rested == nil && $0.opened == nil })
    // A profile that does not answer, or answers about another window, is a refusal.
    #expect(feed.describe(window: 8, browser: 40, then: note))
    _ = feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8))
    _ = feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8, extra: rested))
    #expect(answers.last == "p-b:nil")
    // A window comes forward as it is, asked once of the profile that shows it.
    #expect(!feed.front(window: 9, browser: 40) && !feed.front(window: 99, browser: 40) && feed.front(window: 7, browser: 40))
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8)).front == nil)
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7)).data == Data("15000\n{\"front\":7}".utf8))
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7)).front == nil)
    // An older extension cannot be asked about a window. It is asked to show the tab last seen showing there,
    // which brings the window forward too. It is never asked to rest one.
    let older = Data(#"{"session":"older","version":2,"tabs":[{"id":31,"window":19,"index":0,"title":"T","host":"a.test","active":true,"pinned":false,"audible":false,"discarded":false,"frozen":false,"lastAccessed":0,"procs":[]}]}"#.utf8)
    _ = feed.receive(browser: 40, data: older)
    #expect(feed.front(window: 19, browser: 40) && !feed.sleep(window: 19, browser: 40, id: shadow) && !feed.describe(window: 19, browser: 40, then: note))
    #expect(feed.receive(browser: 40, data: older).data == Data("15000\n{\"show\":31}".utf8))
    // Close is asked once, of the profile that shows the window, and never of an older extension or about a window
    // that is not listed. Whether it went is read from the reports that follow.
    #expect(!feed.close(window: 19, browser: 40) && !feed.close(window: 99, browser: 40) && !feed.close(window: 7, browser: 41))
    #expect(feed.close(window: 8, browser: 40))
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7)).close == nil)
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8)).data == Data("15000\n{\"close\":8}".utf8))
    #expect(feed.has(window: 8, browser: 40))
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [5], window: 12)).close == nil && !feed.has(window: 8, browser: 40))
    _ = feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8))
    // Sleep is asked once, with the shadow the window belongs to. Later reports say where it rests.
    #expect(feed.resting(shadow) == nil && feed.sleep(window: 7, browser: 40, id: shadow))
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7)).data
            == Data("15000\n{\"sleep\":{\"id\":\"\(shadow.uuidString)\",\"window\":7}}".utf8))
    let asleep = #","resting":[{"id":"\#(shadow.uuidString)","window":7}]"#
    #expect(feed.receive(browser: 40, data: profile("a", discarded: [1], window: 7, extra: asleep)).sleep == nil)
    #expect(feed.resting(shadow)?.browser == 40 && feed.resting(shadow)?.window == 7 && feed.resting(UUID()) == nil)
    // Waking goes to the profile where it rests. The report after the request says whether it woke.
    var woke = [Bool]()
    #expect(!feed.wake(UUID()) { woke.append($0) })
    #expect(feed.wake(shadow) { woke.append($0) })
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [2], window: 8)).wake == nil)
    #expect(feed.receive(browser: 40, data: profile("a", discarded: [1], window: 7, extra: asleep)).data
            == Data("15000\n{\"wake\":\"\(shadow.uuidString)\"}".utf8) && woke.isEmpty)
    let answer = #","woken":"\#(shadow.uuidString)""#
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], window: 7, extra: answer)).wake == nil)
    #expect(woke == [true] && feed.resting(shadow) == nil && feed.reports(browser: 40).allSatisfy { $0.woken == nil })
    // A profile that does not say it woke the window is a refusal.
    _ = feed.receive(browser: 40, data: profile("a", discarded: [1], window: 7, extra: asleep))
    #expect(feed.wake(shadow) { woke.append($0) })
    _ = feed.receive(browser: 40, data: profile("a", discarded: [1], window: 7, extra: asleep))
    _ = feed.receive(browser: 40, data: profile("a", discarded: [1], window: 7, extra: asleep))
    #expect(woke == [true, false])
}

@MainActor @Test func aProfileRunningAnotherBuildIsToldTheOneInItsFolder() {
    let feed = TabFeed()
    let running = #","build":"0.6.0""#
    // Nothing is said until the build in the folder is known.
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], extra: running)).build == nil)
    feed.build = "0.7.0"
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1], extra: running)).data == Data("15000\n{\"build\":\"0.7.0\"}".utf8))
    // A profile already running it is told nothing, and neither is an extension too old to load itself again.
    #expect(feed.receive(browser: 40, data: profile("b", loaded: [2], extra: #","build":"0.7.0""#)).data == Data("15000".utf8))
    #expect(feed.receive(browser: 40, data: profile("old", loaded: [3], acts: false)).build == nil)
    // Only digits and dots are ever sent.
    feed.build = "0.7\",\"unload\":[1]"
    #expect(feed.build == nil && feed.receive(browser: 40, data: profile("a", loaded: [1], extra: running)).build == nil)
}

@MainActor @Test func aRestedWindowOpensAgainInTheProfileItCameFrom() throws {
    let feed = TabFeed()
    _ = feed.receive(browser: 40, data: profile("a", loaded: [1]))
    _ = feed.receive(browser: 41, data: profile("b", loaded: [2]))
    _ = feed.receive(browser: 41, data: profile("old", loaded: [3], acts: false))
    #expect(feed.connected(profile: "p-a") && feed.connected(profile: "p-b") && !feed.connected(profile: "p-old"))
    let pages = [Frozen.Page(url: "https://a.test/\"quoted\"\nline", title: "A", pinned: true), Frozen.Page(url: "https://b.test/", title: "B", group: 7)]
    let ask = TabFeed.Opening(id: "W1", pages: pages, showing: 1, place: Frozen.Place(left: -20, top: 30, width: 900, height: 700, state: "maximized"),
                              groups: [Frozen.TabGroup(id: 7, title: "Work \"x\"", color: "blue", collapsed: true)])
    var counts = [Int?]()
    #expect(!feed.open(ask, profile: "p-gone") { counts.append($0) })
    #expect(feed.open(ask, profile: "p-b") { counts.append($0) })
    #expect(feed.receive(browser: 40, data: profile("a", loaded: [1])).open == nil)
    // The request is one line of JSON, whatever the addresses hold.
    let sent = feed.receive(browser: 41, data: profile("b", loaded: [2]))
    let lines = sent.data.split(separator: UInt8(ascii: "\n"))
    #expect(lines.count == 2)
    let body = try #require(try JSONSerialization.jsonObject(with: lines[1]) as? [String: [String: Any]])
    #expect(body["open"]?["id"] as? String == "W1" && body["open"]?["active"] as? Int == 1)
    let tabs = try #require(body["open"]?["tabs"] as? [[String: Any]])
    #expect(tabs.map { $0["url"] as? String } == pages.map(\.url) && tabs.map { $0["pinned"] as? Bool } == [true, false])
    #expect(tabs.map { $0["title"] as? String } == ["A", "B"])
    // Where the window sat goes with it, when that was kept.
    #expect(body["open"]?["place"] as? [String: AnyHashable] == ["left": -20, "top": 30, "width": 900, "height": 700, "state": "maximized"])
    #expect(TabFeed.Opening(id: "W0", pages: pages, showing: nil).json?.contains("place") == false)
    // So do its tab groups, and each tab says which one it was in.
    #expect(tabs.map { $0["group"] as? Int } == [nil, 7])
    #expect((body["open"]?["groups"] as? [[String: AnyHashable]]) == [["id": 7, "title": "Work \"x\"", "color": "blue", "collapsed": true]])
    #expect(TabFeed.Opening(id: "W0", pages: pages, showing: nil).json?.contains("groups") == false)
    // The next report says how many pages opened. It is asked once.
    let done = feed.receive(browser: 41, data: profile("b", loaded: [2, 8, 9], extra: #","opened":{"id":"W1","count":2}"#))
    #expect(counts == [2] && done.open == nil)
    // A large window takes a while to build, and reports keep coming meanwhile. The answer is taken from
    // whichever report carries it, once, and an answer about anything else is not one.
    #expect(feed.open(ask, profile: "p-b") { counts.append($0) })
    #expect(feed.receive(browser: 41, data: profile("b", loaded: [2])).open != nil)
    #expect(feed.receive(browser: 41, data: profile("b", loaded: [2])).open == nil)
    _ = feed.receive(browser: 41, data: profile("b", loaded: [2], extra: #","opened":{"id":"W9","count":7}"#))
    _ = feed.receive(browser: 40, data: profile("a", loaded: [1], extra: #","opened":{"id":"W1","count":7}"#))
    #expect(counts == [2])
    _ = feed.receive(browser: 41, data: profile("b", loaded: [2, 8], extra: #","opened":{"id":"W1","count":1}"#))
    _ = feed.receive(browser: 41, data: profile("b", loaded: [2, 8], extra: #","opened":{"id":"W1","count":1}"#))
    #expect(counts == [2, 1])
    // Asking again gives up on the earlier ask.
    #expect(feed.open(ask, profile: "p-b") { counts.append($0) } && feed.open(ask, profile: "p-b") { counts.append($0) })
    #expect(counts.count == 3 && counts[2] == nil)
    // A window too large for one message to Chrome is refused before anything is asked.
    let huge = TabFeed.Opening(id: "W2", pages: Array(repeating: Frozen.Page(url: String(repeating: "x", count: 4000), title: ""), count: 300), showing: nil)
    #expect(!feed.open(huge, profile: "p-b") { counts.append($0) } && counts.count == 3)
    // Such a window, and one of more tabs than the extension builds, is never closed to rest: it could not come back whole.
    #expect(ask.fits && !huge.fits && !TabFeed.Opening(id: "W3", pages: Array(repeating: pages[1], count: 501), showing: nil).fits)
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

@MainActor @Test func aRestingWindowKeepsTheSiteIconsOfItsPages() {
    let feed = TabFeed()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    // Tabs 1 and 2 are in window 7, both titled T at a.test. Only tab 1's icon has arrived.
    _ = feed.receive(browser: 40, data: profile("a", loaded: [1, 2], icons: #"{"k1":"\#(png.base64EncodedString())"}"#, window: 7))
    let pages = [Frozen.Page(url: "https://a.test/one", title: "T"), Frozen.Page(url: "https://a.test/two", title: "Other"),
                 Frozen.Page(url: "https://b.test/", title: "T"), Frozen.Page(url: "chrome://settings/", title: "Settings")]
    let found = feed.icons(for: pages, window: 7, browser: 40)
    // A page takes the icon of the tab with its site and title, or of another tab of its site. Other sites get none.
    #expect(found.keys == ["k1", "k1", nil, nil] && found.pictures == ["k1": png])
    // Another window, or another browser, has nothing to give.
    #expect(feed.icons(for: pages, window: 8, browser: 40).pictures.isEmpty && feed.icons(for: pages, window: 7, browser: 41).keys == [nil, nil, nil, nil])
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

    // Resting a window: Chrome says what it holds, with full addresses, and then puts it to sleep where it is.
    let page = try #require(feed.reports(browser: pid).flatMap(\.tabs).first { $0.title == "light" })
    // Bringing it forward first changes nothing about which tab is showing.
    let showingBefore = feed.reports(browser: pid).flatMap(\.tabs).first { $0.window == page.window && $0.active }?.id
    #expect(feed.front(window: page.window, browser: pid))
    try await Task.sleep(for: .seconds(1))
    #expect(feed.reports(browser: pid).flatMap(\.tabs).first { $0.window == page.window && $0.active }?.id == showingBefore)
    let found = try #require(await feed.describe(window: page.window, browser: pid))
    #expect(found.window.tabs.contains { $0.title == "light" && $0.url.hasSuffix("/light") })
    let mine = feed.reports(browser: pid).flatMap(\.tabs).filter { $0.window == page.window }
    #expect(found.window.tabs.count == mine.count)
    #expect(feed.reports(browser: pid).allSatisfy { $0.rested == nil })
    let shadow = UUID()
    #expect(feed.sleep(window: page.window, browser: pid, id: shadow))
    var resting = [TabReport.Tab]()
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        resting = feed.reports(browser: pid).flatMap(\.tabs).filter { $0.window == page.window }
        if feed.resting(shadow) != nil, resting.allSatisfy(\.discarded) { break }
    }
    // Every tab is still there, unloaded, in the same order. The mark is not listed as one of them.
    #expect(feed.resting(shadow)?.window == page.window)
    #expect(resting.allSatisfy(\.discarded) && resting.sorted { $0.index < $1.index }.map(\.title) == mine.sorted { $0.index < $1.index }.map(\.title))
    // Waking it brings the same window back, with only the tab that was showing loaded.
    let showing = try #require(found.window.tabs.first(where: \.active)?.title)
    #expect(await feed.wake(shadow))
    var awake = [TabReport.Tab]()
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        awake = feed.reports(browser: pid).flatMap(\.tabs).filter { $0.window == page.window }
        if feed.resting(shadow) == nil, awake.contains(where: { $0.active && !$0.discarded }) { break }
    }
    #expect(feed.resting(shadow) == nil && awake.count == mine.count)
    #expect(awake.filter { !$0.discarded }.map(\.title) == [showing] && awake.first { $0.active }?.title == showing)

    // A window is built from its addresses whenever it is asked for, even while one that holds the very same
    // pages is open: nothing guesses that the two are one. Only the tab that was showing loads.
    let before = Set(feed.reports(browser: pid).flatMap(\.tabs).map(\.window))
    #expect(feed.connected(profile: found.profile))
    let held = found.window.tabs.map { Frozen.Page(url: $0.url, title: $0.title, pinned: $0.pinned) }
    let pages = held
    let ask = TabFeed.Opening(id: "check", pages: pages, showing: found.window.tabs.firstIndex(where: \.active))
    #expect(await feed.open(ask, profile: found.profile) == pages.count)
    var built = [TabReport.Tab]()
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        built = feed.reports(browser: pid).flatMap(\.tabs).filter { !before.contains($0.window) }.sorted { $0.index < $1.index }
        if built.count == pages.count, built.filter({ !$0.discarded }).count == 1 { break }
    }
    #expect(Set(built.map(\.window)).count == 1 && built.map(\.title) == pages.map(\.title))
    // Only web pages wait. Anything else, such as a blank tab, opens as it is.
    let direct = found.window.tabs.filter { $0.active || !$0.url.hasPrefix("http") }.map(\.title)
    #expect(direct.contains(showing) && built.filter { !$0.discarded }.map(\.title) == direct)
    #expect(pages.count > direct.count && built.filter(\.discarded).allSatisfy { $0.procs.isEmpty && ($0.host == "127.0.0.1" || $0.host == "localhost") })
    // Opening one of the others loads its page.
    let unopened = built.first { $0.discarded }
    let later = try #require(unopened)
    #expect(feed.show(tab: later.id, browser: pid))
    var loaded: TabReport.Tab?
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        loaded = feed.reports(browser: pid).flatMap(\.tabs).first { $0.window == later.window && $0.title == later.title && $0.active && !$0.discarded && !$0.procs.isEmpty }
        if loaded != nil { break }
    }
    #expect(loaded != nil)

    // Resting a window closes it, once it has been described. Then it is gone, and Wake builds it again from what
    // was written down, where it sat. Another window of the profile is open, so its extension keeps reporting.
    let last = try #require(await feed.describe(window: page.window, browser: pid))
    #expect(last.window.tabs.map(\.url) == found.window.tabs.map(\.url) && last.window.place != nil)
    let others = Set(feed.reports(browser: pid).flatMap(\.tabs).map(\.window)).subtracting([page.window])
    #expect(feed.close(window: page.window, browser: pid))
    for _ in 0..<20 where feed.has(window: page.window, browser: pid) { try await Task.sleep(for: .milliseconds(500)) }
    #expect(!feed.has(window: page.window, browser: pid))
    #expect(Set(feed.reports(browser: pid).flatMap(\.tabs).map(\.window)) == others)
    let gone = TabFeed.Opening(id: "closed", pages: held, showing: found.window.tabs.firstIndex(where: \.active), place: last.window.place)
    #expect(await feed.open(gone, profile: found.profile) == held.count)
    var back = [TabReport.Tab]()
    for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        back = feed.reports(browser: pid).flatMap(\.tabs).filter { !others.contains($0.window) }.sorted { $0.index < $1.index }
        if back.count == held.count, back.filter({ !$0.discarded }).count == 1 { break }
    }
    #expect(Set(back.map(\.window)).count == 1 && back.map(\.title) == held.map(\.title))
    #expect(back.first { $0.active }?.title == showing)

    // Told that its folder holds another build, the extension loads itself again, once. It keeps its name,
    // and the tabs standing for pages that have not loaded yet are still there afterwards.
    let sessions = Set(feed.reports(browser: pid).map(\.session))
    let waitingBefore = feed.reports(browser: pid).flatMap(\.tabs).filter { $0.window == later.window && $0.discarded }.map(\.title).sorted()
    feed.build = "99.0"
    // The next reply carries it. Asking for anything brings that reply at once.
    #expect(feed.front(window: later.window, browser: pid))
    var renewed: TabReport?
    for _ in 0..<40 {
        try await Task.sleep(for: .milliseconds(500))
        renewed = feed.reports(browser: pid).first { !sessions.contains($0.session) }
        if renewed != nil { break }
    }
    let again = try #require(renewed)
    #expect(again.profile == found.profile && again.acts && again.build != "99.0")
    #expect(!waitingBefore.isEmpty && again.tabs.filter { $0.window == later.window && $0.discarded }.map(\.title).sorted() == waitingBefore)
    try await Task.sleep(for: .seconds(6))
    #expect(Set(feed.reports(browser: pid).map(\.session)).subtracting(sessions).count == 1)
}

@Test func chromeProfilesSayWhichHaveTheExtension() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "profiles-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func write(_ path: String, _ text: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    #expect(ChromeProfile.all(in: root, extension: "abc").isEmpty)
    try write("Local State", #"""
    {"profile":{"info_cache":{
      "Default":{"name":"Home","active_time":1000.5},
      "Profile 1":{"name":"Work","active_time":3000},
      "Profile 2":{"name":"","active_time":2000},
      "Profile 3":{"name":"Off","active_time":500},
      "Guest Profile":{"name":"Guest"},
      "Profile 9":{"name":"Gone soon","is_ephemeral":true},
      "../Elsewhere":{"name":"No"}}}}
    """#)
    try write("Default/Secure Preferences", #"{"extensions":{"settings":{"abc":{"location":4,"path":"/x"},"other":{}}}}"#)
    try write("Profile 1/Secure Preferences", #"{"extensions":{"settings":{"other":{}}}}"#)
    try write("Profile 1/Preferences", #"{"extensions":{"settings":{}}}"#)
    try write("Profile 2/Preferences", #"{"extensions":{"settings":{"abc":{"disable_reasons":[]}}}}"#)
    try write("Profile 3/Secure Preferences", #"{"extensions":{"settings":{"abc":{"disable_reasons":[1]}}}}"#)
    let found = ChromeProfile.all(in: root, extension: "abc")
    // The most recently used first. A profile with no name goes by its folder. Guests and passing profiles are left out.
    #expect(found.map(\.id) == ["Profile 1", "Profile 2", "Default", "Profile 3"])
    #expect(found.map(\.name) == ["Work", "Profile 2", "Home", "Off"])
    #expect(found.map(\.tabMap) == [.missing, .on, .on, .off])
    // A profile is found by the name its extension keeps in that profile's own store, wherever in a file it sits.
    let name = "4dcaaef1-9f05-4e90-bb9f-c74892c14413", other = "8473b002-86db-4e5a-a87d-7445c6b5efd6"
    #expect(ChromeProfile.folder(named: name, in: root, extension: "abc") == nil)
    try write("Profile 2/Local Extension Settings/abc/000003.ldb", "\u{01}profile\u{26}\"\(name)\"\u{00}renewed")
    try write("Default/Local Extension Settings/abc/000004.log", "x\"\(other)\"")
    try write("Profile 1/Local Extension Settings/other/000003.ldb", "\"\(name)\"")
    try write("Guest Profile/Local Extension Settings/abc/000003.ldb", "\"\(name)\"")
    try write("Profile 3/Local Extension Settings/abc/LOG", name)
    #expect(ChromeProfile.folder(named: name, in: root, extension: "abc") == "Profile 2")
    #expect(ChromeProfile.folder(named: other, in: root, extension: "abc") == "Default")
    #expect(ChromeProfile.folder(named: "nobody", in: root, extension: "abc") == nil)
    #expect(ChromeProfile.folder(named: UUID().uuidString.lowercased(), in: root, extension: "abc") == nil)
    #expect(found[0].used == Date(timeIntervalSince1970: 3000))
}
