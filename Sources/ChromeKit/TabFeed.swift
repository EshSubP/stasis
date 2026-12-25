import Foundation
import Observation
import ProcessKit
import notify

/// Receives tab reports pushed by the Stasis Tab Map helper. The reply to each
/// report is the delay before the next one, so Stasis sets the pace and the
/// helper stops by itself when Stasis quits. Reports stay in memory only.
/// A reply can also carry tabs for that profile to unload, one to show, or a window to
/// describe, put to sleep, wake or build again. Those are the only things Stasis ever asks of Chrome,
/// and only for tabs and windows the user picks. What a described window holds goes
/// straight to whoever asked. It is never kept here or handed to another program.
/// Message 0 asks for the current reports. Any other ID is a browser PID.
@MainActor @Observable
package final class TabFeed {
    package nonisolated static var defaultName: String { "local.stasis.tabmap.\(getuid())" }

    private struct Entry {
        let report: TabReport
        let received: Date
        let wait: Int
        func fresh(_ now: Date) -> Bool { now.timeIntervalSince(received) < Double(wait) * 3 / 1000 + 2 }
    }

    /// What the helper gets back: its next delay, then anything its profile should do first.
    package struct Reply: Equatable, Sendable {
        package let wait: Int
        package let unload: [Int]
        package var show: Int?
        /// A window to bring forward as it is.
        package var front: Int?
        /// A window to describe, with the address of each tab.
        package var rest: Int?
        /// A window to put to sleep, with the ID of its shadow, as JSON.
        package var sleep: String?
        /// A window to close, which the profile has just described.
        package var close: Int?
        /// The shadow of a resting window to wake.
        package var wake: String?
        /// A window to build again from its addresses, as JSON.
        package var open: String?
        /// The build of the extension in the folder Chrome loads it from, for a profile running another one.
        package var build: String?
        package var data: Data {
            var asks = [String]()
            if !unload.isEmpty { asks.append("\"unload\":\(unload)") }
            if let show { asks.append("\"show\":\(show)") }
            if let front { asks.append("\"front\":\(front)") }
            if let rest { asks.append("\"rest\":\(rest)") }
            if let sleep { asks.append("\"sleep\":\(sleep)") }
            if let close { asks.append("\"close\":\(close)") }
            if let wake { asks.append("\"wake\":\"\(wake)\"") }
            if let open { asks.append("\"open\":\(open)") }
            if let build { asks.append("\"build\":\"\(build)\"") }
            return Data((asks.isEmpty ? String(wait) : "\(wait)\n{\(asks.joined(separator: ","))}").utf8)
        }
    }

    /// Requests for one profile. `sent` is answered by that profile's next report.
    private struct Requests {
        var waiting = Set<Int>()
        var sent = Set<Int>()
        var kept = Set<Int>()
        var show: Int?
        /// A window to bring forward.
        var front: Int?
        /// A window to describe, and the one the last reply asked about.
        var rest: Int?
        var resting: Int?
        /// A window to put to sleep, and the shadow it belongs to.
        var sleep: (window: Int, id: UUID)?
        /// A window to close.
        var close: Int?
        /// A resting window to wake, and the one the last reply asked for.
        var wake: UUID?
        var waking: UUID?
        /// A window to build again, and the ones asked for that have not been answered yet.
        var open: Opening?
        var opening = Set<String>()
        var idle: Bool {
            waiting.isEmpty && sent.isEmpty && kept.isEmpty && show == nil && front == nil && rest == nil && resting == nil && sleep == nil
                && close == nil && wake == nil && waking == nil && open == nil && opening.isEmpty
        }
    }

    /// A window to build again from its addresses, in the profile it came from, when it is no longer in Chrome.
    package struct Opening: Equatable, Sendable {
        package let id: String
        package let pages: [Frozen.Page]
        package let showing: Int?
        /// Where it sat on screen, when that was kept.
        package let place: Frozen.Place?
        /// Its tab groups, which the pages name.
        package let groups: [Frozen.TabGroup]?

        package init(id: String, pages: [Frozen.Page], showing: Int?, place: Frozen.Place? = nil, groups: [Frozen.TabGroup]? = nil) {
            self.id = id
            self.pages = pages
            self.showing = showing
            self.place = place
            self.groups = groups
        }

        /// Whether Chrome can be asked to build it: it has to fit in one message, and the extension builds 500 tabs at most.
        package var fits: Bool { pages.count <= 500 && json != nil }

        /// Nil when it would not fit in one message to Chrome.
        var json: String? {
            let tabs = pages.map { page -> [String: Any] in
                var tab: [String: Any] = ["url": page.url, "title": page.title, "pinned": page.pinned]
                if let group = page.group { tab["group"] = group }
                return tab
            }
            var ask: [String: Any] = ["id": id, "tabs": tabs]
            if let showing { ask["active"] = showing }
            if let groups, !groups.isEmpty {
                ask["groups"] = groups.map { ["id": $0.id, "title": $0.title, "color": $0.color, "collapsed": $0.collapsed] as [String: Any] }
            }
            if let place {
                ask["place"] = ["left": place.left, "top": place.top, "width": place.width, "height": place.height, "state": place.state]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: ask, options: [.sortedKeys]), data.count < 800_000 else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Set while a view shows tabs. Sweeps slow down otherwise.
    package var live = false
    /// How many other places are listing windows right now. They keep sweeps quick as well.
    package var watchers = 0
    private var entries: [Int32: [String: Entry]] = [:]
    private var requests: [Int32: [String: Requests]] = [:]
    /// The build of the extension in the folder Chrome loads it from. A profile that runs another build, and knows
    /// how, is told so on each reply and loads itself again. Digits and dots only.
    package var build: String? { didSet { if let build, build.isEmpty || !build.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) { self.build = nil } } }
    /// Site icons by key, as PNG data. Kept in memory only.
    private var icons: [String: Data] = [:]
    @ObservationIgnored private var wake: String?
    @ObservationIgnored private var port: CFMessagePort?
    /// Who is waiting to hear what a window holds, by browser and profile.
    @ObservationIgnored private var describing = [String: (ask: Int, then: (TabReport.Rested?) -> Void)]()
    @ObservationIgnored private var asks = 0
    /// Who is waiting to hear that a window opened, by the ID of the request.
    @ObservationIgnored private var awaited = [String: (Int?) -> Void]()

    package init() {}

    @discardableResult
    package func start(name: String = TabFeed.defaultName) -> Bool {
        guard port == nil else { return true }
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, id, data, info in
            guard let info else { return nil }
            let feed = Unmanaged<TabFeed>.fromOpaque(info).takeUnretainedValue()
            let body = data as Data?
            let reply = MainActor.assumeIsolated { () -> Data? in
                if id == 0 { return try? JSONEncoder().encode(feed.snapshot()) }
                return body.map { feed.receive(browser: id, data: $0).data }
            }
            return reply.map { Unmanaged.passRetained($0 as CFData) }
        }, &context, nil) else { return false }
        CFMessagePortSetDispatchQueue(port, .main)
        self.port = port
        wake = name + ".wake"
        return true
    }

    package func stop() {
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        wake = nil
        entries = [:]
        requests = [:]
        icons = [:]
        for key in Array(describing.keys) { described(key, nil) }
        for id in Array(awaited.keys) { opened(id, nil) }
    }

    /// Stores a report and answers with the helper's next delay and any tabs to unload.
    package func receive(browser: Int32, data: Data, now: Date = .now) -> Reply {
        let wait = live || watchers > 0 ? 2_000 : 15_000
        guard browser > 0, data.count <= 8_000_000,
              var report = try? JSONDecoder().decode(TabReport.self, from: data) else { return Reply(wait: wait, unload: []) }
        store(report.icons ?? [:])
        report.icons = nil
        // Answers go to whoever asked. The report that is kept, and handed to other programs, never carries them.
        let rested = report.rested, answer = report.opened, woken = report.woken
        report.rested = nil
        report.opened = nil
        report.woken = nil
        var next = entries.compactMapValues { senders in
            let kept = senders.filter { $0.value.fresh(now) }
            return kept.isEmpty ? nil : kept
        }
        next[browser, default: [:]][report.session] = Entry(report: report, received: now, wait: wait)
        entries = next

        // This report was made after the profile acted on what the last reply asked.
        var asked = requests[browser]?[report.session] ?? Requests()
        let loaded = Set(report.tabs.filter { !$0.discarded }.map(\.id))
        asked.kept = asked.kept.union(asked.sent).intersection(loaded)
        asked.sent = asked.waiting.intersection(loaded)
        asked.waiting = []
        let show = asked.show.flatMap { id in report.tabs.contains { $0.id == id } ? id : nil }
        asked.show = nil
        let front = asked.front.flatMap { id in report.tabs.contains { $0.window == id } ? id : nil }
        asked.front = nil
        if let window = asked.resting { described("\(browser) \(report.session)", rested?.window == window ? rested : nil) }
        // A window takes a while to build and reports go on meanwhile, so the answer is in whichever one follows
        // the end of that. Whoever asked gives up by themselves if it never comes.
        if let answer, asked.opening.remove(answer.id) != nil { opened(answer.id, answer.count) }
        asked.opening = asked.opening.filter { awaited[$0] != nil }
        let windows = Set(report.tabs.map(\.window))
        asked.resting = asked.rest.flatMap { windows.contains($0) ? $0 : nil }
        if asked.rest != nil, asked.resting == nil { described("\(browser) \(report.session)", nil) }
        asked.rest = nil
        let sleep = asked.sleep.flatMap { windows.contains($0.window) ? "{\"id\":\"\($0.id.uuidString)\",\"window\":\($0.window)}" : nil }
        asked.sleep = nil
        let close = asked.close.flatMap { windows.contains($0) ? $0 : nil }
        asked.close = nil
        if let id = asked.waking { opened(id.uuidString, woken == id.uuidString ? 1 : nil) }
        asked.waking = asked.wake
        asked.wake = nil
        let open = asked.open
        if let open { asked.opening.insert(open.id) }
        asked.open = nil
        requests[browser, default: [:]][report.session] = asked
        // Forget profiles that stopped reporting, and ones with nothing outstanding.
        requests = requests.reduce(into: [:]) { result, item in
            let current = item.value.filter { next[item.key]?[$0.key] != nil && !$0.value.idle }
            if !current.isEmpty { result[item.key] = current }
        }
        return Reply(wait: wait, unload: asked.sent.sorted(), show: show, front: front, rest: asked.resting, sleep: sleep, close: close,
                     wake: asked.waking?.uuidString, open: open?.json,
                     build: report.renews && report.build != build ? build : nil)
    }

    // MARK: Windows

    private func described(_ key: String, _ window: TabReport.Rested?) { describing.removeValue(forKey: key)?.then(window) }
    private func opened(_ id: String, _ count: Int?) { awaited.removeValue(forKey: id)?(count) }

    /// The profile whose current extension reports this window.
    private func owner(window: Int, browser: Int32, now: Date) -> (session: String, profile: String)? {
        for (session, entry) in entries[browser] ?? [:]
        where entry.fresh(now) && entry.report.acts && entry.report.tabs.contains(where: { $0.window == window }) {
            if let profile = entry.report.profile { return (session, profile) }
        }
        return nil
    }

    /// Whether any current report still lists the window.
    package func has(window: Int, browser: Int32, now: Date = .now) -> Bool {
        (entries[browser] ?? [:]).values.contains { $0.fresh(now) && $0.report.tabs.contains { $0.window == window } }
    }

    /// Whether the profile that gave itself this name is reporting, and can open a window.
    package func connected(profile: String, now: Date = .now) -> Bool { home(of: profile, now: now) != nil }

    private func home(of profile: String, now: Date) -> (browser: Int32, session: String)? {
        for (browser, senders) in entries {
            for (session, entry) in senders where entry.fresh(now) && entry.report.acts && entry.report.profile == profile {
                return (browser, session)
            }
        }
        return nil
    }

    /// Asks the profile that shows the window for the address and title of each tab in it.
    /// `then` hears the profile's name and the tabs from its next report, or nil when it did not say.
    /// False, and `then` is never called, when no current extension reports the window.
    @discardableResult
    package func describe(window: Int, browser: Int32, now: Date = .now,
                          then: @escaping (_ profile: String, _ window: TabReport.Rested?) -> Void) -> Bool {
        guard let owner = owner(window: window, browser: browser, now: now) else { return false }
        let key = "\(browser) \(owner.session)"
        described(key, nil)
        asks += 1
        describing[key] = (asks, { then(owner.profile, $0) })
        requests[browser, default: [:]][owner.session, default: Requests()].rest = window
        hurry()
        return true
    }

    /// As above, giving up after a few seconds without an answer.
    package func describe(window: Int, browser: Int32) async -> (profile: String, window: TabReport.Rested)? {
        await withCheckedContinuation { waiting in
            let asked = describe(window: window, browser: browser) { profile, found in
                waiting.resume(returning: found.map { (profile, $0) })
            }
            guard asked, let owner = owner(window: window, browser: browser, now: .now) else {
                if !asked { waiting.resume(returning: nil) }
                return
            }
            let key = "\(browser) \(owner.session)", ask = asks
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                // A later question to the same profile is left to its own wait.
                if self?.describing[key]?.ask == ask { self?.described(key, nil) }
            }
        }
    }

    /// Asks the profile that shows the window to bring it forward as it is, whichever tab is showing in it.
    @discardableResult
    package func front(window: Int, browser: Int32, now: Date = .now) -> Bool {
        if let owner = owner(window: window, browser: browser, now: now) {
            requests[browser, default: [:]][owner.session, default: Requests()].front = window
            hurry()
            return true
        }
        // An older extension cannot be asked about a window, but it can show the tab that was last seen showing there.
        for entry in (entries[browser] ?? [:]).values where entry.fresh(now) && entry.report.shows {
            if let tab = entry.report.tabs.first(where: { $0.window == window && $0.active }) { return show(tab: tab.id, browser: browser, now: now) }
        }
        return false
    }

    /// Asks the profile that shows the window to put it to sleep where it is: every tab unloaded, the window
    /// minimised, and marked with the ID of its shadow. Later reports list it as resting.
    @discardableResult
    package func sleep(window: Int, browser: Int32, id: UUID, now: Date = .now) -> Bool {
        guard let owner = owner(window: window, browser: browser, now: now) else { return false }
        requests[browser, default: [:]][owner.session, default: Requests()].sleep = (window, id)
        hurry()
        return true
    }

    /// Asks the profile that shows the window to close it. Only a window that profile has just described closes,
    /// so what it held is always written down first. Chrome can still ask whether to leave a page, and nothing
    /// answers here: later reports say whether the window went. False when no current extension reports it.
    @discardableResult
    package func close(window: Int, browser: Int32, now: Date = .now) -> Bool {
        guard let owner = owner(window: window, browser: browser, now: now) else { return false }
        requests[browser, default: [:]][owner.session, default: Requests()].close = window
        hurry()
        return true
    }

    /// Where the window of a shadow is resting, if a current report lists it.
    package func resting(_ id: UUID, now: Date = .now) -> (browser: Int32, window: Int)? {
        for (browser, senders) in entries {
            for entry in senders.values where entry.fresh(now) {
                if let found = entry.report.resting?.first(where: { $0.id == id.uuidString }) { return (browser, found.window) }
            }
        }
        return nil
    }

    /// Asks the profile where the shadow's window is resting to wake it. `then` hears whether it did.
    /// False, and `then` is never called, when no current extension lists it.
    @discardableResult
    package func wake(_ id: UUID, now: Date = .now, then: @escaping (Bool) -> Void) -> Bool {
        for (browser, senders) in entries {
            for (session, entry) in senders
            where entry.fresh(now) && entry.report.acts && entry.report.resting?.contains(where: { $0.id == id.uuidString }) == true {
                opened(id.uuidString, nil)
                awaited[id.uuidString] = { then($0 != nil) }
                requests[browser, default: [:]][session, default: Requests()].wake = id
                hurry()
                return true
            }
        }
        return false
    }

    /// As above, giving up after a few seconds without an answer.
    package func wake(_ id: UUID) async -> Bool {
        await withCheckedContinuation { waiting in
            guard wake(id, then: { waiting.resume(returning: $0) }) else { return waiting.resume(returning: false) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                self?.opened(id.uuidString, nil)
            }
        }
    }

    /// Asks the named profile to build a window again from its addresses. `then` hears how many pages opened, or nil
    /// when the profile did not answer. False, and `then` is never called, when that profile is not reporting
    /// or the window is too large for one message.
    @discardableResult
    package func open(_ opening: Opening, profile: String, now: Date = .now, then: @escaping (Int?) -> Void) -> Bool {
        guard let home = home(of: profile, now: now), opening.json != nil else { return false }
        opened(opening.id, nil)
        awaited[opening.id] = then
        requests[home.browser, default: [:]][home.session, default: Requests()].open = opening
        hurry()
        return true
    }

    /// As above, giving up after a while. Opening hundreds of pages takes Chrome a good while.
    package func open(_ opening: Opening, profile: String) async -> Int? {
        await withCheckedContinuation { waiting in
            guard open(opening, profile: profile, then: { waiting.resume(returning: $0) }) else {
                return waiting.resume(returning: nil)
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                self?.opened(opening.id, nil)
            }
        }
    }

    /// Keeps well-formed PNG icons of a sensible size. Starts over rather than grow without bound.
    private func store(_ incoming: [String: String]) {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var next = icons.count + incoming.count > 4_000 ? [:] : icons
        for (key, text) in incoming.prefix(200) where key.count <= 32 && text.count <= 32_000 {
            if let image = Data(base64Encoded: text), image.starts(with: png) { next[key] = image }
        }
        if next != icons { icons = next }
    }

    /// The site icon a tab named, if its profile has sent it.
    package func icon(_ key: String?) -> Data? { key.flatMap { icons[$0] } }

    /// The site icons for the pages of a window, from what its tabs last reported. A report carries no address,
    /// so a page is matched to the tab with its site and title, and failing that to any tab of the same site.
    /// `keys` has one entry for each page, nil where there is no icon, and `pictures` has the PNG for each key.
    /// The pictures are few and small enough to keep with a shadow.
    package func icons(for pages: [Frozen.Page], window: Int, browser: Int32, now: Date = .now)
        -> (keys: [String?], pictures: [String: Data]) {
        var exact = [String: String](), site = [String: String]()
        for entry in (entries[browser] ?? [:]).values where entry.fresh(now) {
            for tab in entry.report.tabs where tab.window == window {
                guard let key = tab.icon, icons[key] != nil else { continue }
                exact[tab.host + "\n" + tab.title] = key
                if site[tab.host] == nil { site[tab.host] = key }
            }
        }
        var pictures = [String: Data](), size = 0
        let keys = pages.map { page -> String? in
            guard let key = exact[page.host + "\n" + page.title] ?? (page.host.isEmpty ? nil : site[page.host]),
                  let picture = icons[key] else { return nil }
            if pictures[key] == nil {
                guard pictures.count < 80, size + picture.count <= 400_000 else { return nil }
                pictures[key] = picture
                size += picture.count
            }
            return key
        }
        return (keys, pictures)
    }

    /// Ends the helpers' wait, so a request reaches Chrome at once.
    private func hurry() {
        if let wake { notify_post(wake) }
    }

    /// Asks the profile that reported the tab to bring it to the front in Chrome.
    @discardableResult
    package func show(tab: Int, browser: Int32, now: Date = .now) -> Bool {
        for (session, entry) in entries[browser] ?? [:]
        where entry.fresh(now) && entry.report.shows && entry.report.tabs.contains(where: { $0.id == tab }) {
            requests[browser, default: [:]][session, default: Requests()].show = tab
            hurry()
            return true
        }
        return false
    }

    /// Queues tabs for their own profile to unload on its next sweep. Returns the tabs
    /// accepted: loaded ones in a current report from an extension that can unload.
    @discardableResult
    package func unload(tabs: Set<Int>, browser: Int32, now: Date = .now) -> Set<Int> {
        var accepted = Set<Int>()
        for (session, entry) in entries[browser] ?? [:] where entry.fresh(now) && entry.report.acts {
            let mine = tabs.intersection(entry.report.tabs.filter { !$0.discarded }.map(\.id))
            guard !mine.isEmpty else { continue }
            var asked = requests[browser]?[session] ?? Requests()
            asked.waiting.formUnion(mine)
            asked.kept.subtract(mine)
            requests[browser, default: [:]][session] = asked
            accepted.formUnion(mine)
        }
        if !accepted.isEmpty { hurry() }
        return accepted
    }

    /// Tabs with an unload request that Chrome has not answered yet.
    package func unloading(browser: Int32) -> Set<Int> {
        (requests[browser] ?? [:]).values.reduce(into: []) { $0.formUnion($1.waiting.union($1.sent)) }
    }

    /// Tabs Chrome left loaded after an unload request.
    package func kept(browser: Int32) -> Set<Int> {
        (requests[browser] ?? [:]).values.reduce(into: []) { $0.formUnion($1.kept) }
    }

    /// Current reports for one browser process, oldest first.
    package func reports(browser: Int32, now: Date = .now) -> [TabReport] {
        (entries[browser] ?? [:]).values.filter { $0.fresh(now) }
            .sorted { $0.received < $1.received }.map(\.report)
    }

    /// Browser PIDs with a current report.
    package func browsers(now: Date = .now) -> [Int32] {
        entries.filter { $0.value.values.contains { $0.fresh(now) } }.keys.sorted()
    }

    private func snapshot() -> [String: [TabReport]] {
        Dictionary(uniqueKeysWithValues: browsers().map { (String($0), reports(browser: $0)) })
    }

    /// Asks a running Stasis for its current reports, keyed by browser PID.
    /// Returns nil when Stasis isn't running. For the stdio helper.
    package nonisolated static func current(name: String = TabFeed.defaultName) -> [Int32: [TabReport]]? {
        guard let port = CFMessagePortCreateRemote(nil, name as CFString) else { return nil }
        var response: Unmanaged<CFData>?
        guard CFMessagePortSendRequest(port, 0, nil, 2, 2, CFRunLoopMode.defaultMode.rawValue, &response) == kCFMessagePortSuccess,
              let data = response?.takeRetainedValue() as Data?, data.count <= 16_000_000,
              let reports = try? JSONDecoder().decode([String: [TabReport]].self, from: data) else { return nil }
        return Dictionary(uniqueKeysWithValues: reports.compactMap { key, value in Int32(key).map { ($0, value) } })
    }
}
