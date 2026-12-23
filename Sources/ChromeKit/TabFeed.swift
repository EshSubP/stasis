import Foundation
import Observation
import ProcessKit
import notify

/// Receives tab reports pushed by the Stasis Tab Map helper. The reply to each
/// report is the delay before the next one, so Stasis sets the pace and the
/// helper stops by itself when Stasis quits. Reports stay in memory only.
/// A reply can also carry tabs for that profile to unload, or one to show. Those
/// are the only things Stasis ever asks of Chrome, and only for tabs the user picks.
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
        package var data: Data {
            var asks = [String]()
            if !unload.isEmpty { asks.append("\"unload\":\(unload)") }
            if let show { asks.append("\"show\":\(show)") }
            return Data((asks.isEmpty ? String(wait) : "\(wait)\n{\(asks.joined(separator: ","))}").utf8)
        }
    }

    /// Requests for one profile. `sent` is answered by that profile's next report.
    private struct Requests {
        var waiting = Set<Int>()
        var sent = Set<Int>()
        var kept = Set<Int>()
        var show: Int?
        var idle: Bool { waiting.isEmpty && sent.isEmpty && kept.isEmpty && show == nil }
    }

    /// Set while a view shows tabs. Sweeps slow down otherwise.
    package var live = false
    private var entries: [Int32: [String: Entry]] = [:]
    private var requests: [Int32: [String: Requests]] = [:]
    /// Site icons by key, as PNG data. Kept in memory only.
    private var icons: [String: Data] = [:]
    @ObservationIgnored private var wake: String?
    @ObservationIgnored private var port: CFMessagePort?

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
    }

    /// Stores a report and answers with the helper's next delay and any tabs to unload.
    package func receive(browser: Int32, data: Data, now: Date = .now) -> Reply {
        let wait = live ? 2_000 : 15_000
        guard browser > 0, data.count <= 8_000_000,
              var report = try? JSONDecoder().decode(TabReport.self, from: data) else { return Reply(wait: wait, unload: []) }
        store(report.icons ?? [:])
        report.icons = nil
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
        requests[browser, default: [:]][report.session] = asked
        // Forget profiles that stopped reporting, and ones with nothing outstanding.
        requests = requests.reduce(into: [:]) { result, item in
            let current = item.value.filter { next[item.key]?[$0.key] != nil && !$0.value.idle }
            if !current.isEmpty { result[item.key] = current }
        }
        return Reply(wait: wait, unload: asked.sent.sorted(), show: show)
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

    /// Ends the helpers' wait, so a request reaches Chrome at once.
    private func hurry() {
        if let wake { notify_post(wake) }
    }

    /// Asks the profile that reported the tab to bring it to the front in Chrome.
    @discardableResult
    package func show(tab: Int, browser: Int32, now: Date = .now) -> Bool {
        for (session, entry) in entries[browser] ?? [:]
        where entry.fresh(now) && entry.report.acts && entry.report.tabs.contains(where: { $0.id == tab }) {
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
