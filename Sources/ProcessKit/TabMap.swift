import Foundation

/// One sweep from one Chrome profile, as sent by the Stasis Tab Map extension.
package struct TabReport: Codable, Sendable {
    package struct Process: Codable, Sendable, Equatable {
        /// Chrome's renderer ID. Matches `ProcessNode.chromeClient` within one browser.
        package let id: Int32
        /// "main" when the renderer runs the tab's page itself, else "frame" or "prerender".
        package let kind: String
        package let hosts: [String]
    }

    package struct Tab: Codable, Sendable, Identifiable {
        package let id: Int
        package let window: Int
        package let index: Int
        package let title: String
        package let host: String
        package let active: Bool
        package let pinned: Bool
        package let audible: Bool
        package let discarded: Bool
        package let frozen: Bool
        package let lastAccessed: Double
        /// Names the tab's site icon. Tabs with the same icon share a key.
        package let icon: String?
        package let procs: [Process]

        package var name: String { title.isEmpty ? (host.isEmpty ? "Untitled" : host) : title }
    }

    /// What is in one window, with full addresses. Sent once, for a window the user chose to rest.
    package struct Rested: Codable, Sendable, Equatable {
        package struct Page: Codable, Sendable, Equatable {
            package let url: String
            package let title: String
            package let pinned: Bool
            package let active: Bool
            /// The tab group it is in, by Chrome's ID for the group. Nil outside one.
            package let group: Int?
        }
        package let window: Int
        package let tabs: [Page]
        /// The window's tab groups. Nil when it has none, or from an extension that does not say.
        package let groups: [Frozen.TabGroup]?
        /// Where the window sits on screen. Nil from an extension that does not say.
        package let place: Frozen.Place?
    }

    /// A window that is resting in Chrome: unloaded, minimised, and marked with the ID of its shadow.
    package struct Resting: Codable, Sendable, Equatable {
        package let id: String
        package let window: Int
    }

    /// The answer to a request to build a rested window again.
    package struct Opened: Codable, Sendable, Equatable {
        package let id: String
        /// How many of its pages Chrome opened.
        package let count: Int
    }

    /// The extension version that can unload and show tabs, sends icons, and rests and wakes windows.
    package static let current = 6

    package let session: String
    package let tabs: [Tab]
    /// What this profile's extension speaks. Older ones only report.
    package let version: Int?
    /// The name this profile gave itself. It stays the same when Chrome restarts.
    package let profile: String?
    /// PNG site icons by key, base64. Each travels once per connection.
    package var icons: [String: String]?
    /// The extension's own version, from its manifest.
    package let build: String?
    /// The windows of this profile that are resting.
    package let resting: [Resting]?
    /// Answers to what the last reply asked. The feed takes these out before it keeps the report.
    package var rested: Rested?
    package var opened: Opened?
    package var woken: String?
    package var acts: Bool { version == TabReport.current }
    /// Any extension since the second version can show a tab, which is enough to go to a window.
    package var shows: Bool { (version ?? 0) >= 2 }
    /// Since the sixth version an extension loads itself again when told a newer build is in its folder.
    package var renews: Bool { (version ?? 0) >= 6 }
}

/// Chrome renderers joined to the tabs they serve. Memory always belongs to a
/// process. A renderer shared by several tabs is one row, never split between them.
package struct TabMemory: Sendable {
    package struct Use: Sendable, Identifiable {
        package let tab: TabReport.Tab
        package let window: Int
        package let kind: String
        package let hosts: [String]
        package var id: Int { tab.id }
        package var main: Bool { kind == "main" }
    }

    package struct Row: Sendable, Identifiable {
        package let node: ProcessNode
        package let uses: [Use]
        package var id: ProcessID { node.id }
        /// Tabs whose own page runs here. Empty when the renderer only serves embedded frames.
        package var pages: [Use] { uses.filter(\.main) }
        package var shared: Bool { uses.count > 1 }
    }

    /// A renderer with the renderers that only serve frames or preloaded pages of one
    /// of its own tabs. Each process still belongs to one group and is counted once.
    package struct Group: Sendable, Identifiable {
        package let row: Row
        package let frames: [Row]
        package var id: ProcessID { row.id }
        package var bytes: UInt64 { frames.reduce(row.node.bytes) { $0 + $1.node.bytes } }
        package var cpu: Double? {
            let readings = ([row] + frames).compactMap(\.node.cpu)
            return readings.isEmpty ? nil : readings.reduce(0, +)
        }
        package func matches(_ query: String) -> Bool { row.matches(query) || frames.contains { $0.matches(query) } }
        /// Where its first tab sits in the tab strip, so a window can list its tabs the way Chrome shows them.
        package var position: Int {
            let uses = row.pages.isEmpty ? ([row] + frames).flatMap(\.uses) : row.pages
            return uses.map(\.tab.index).min() ?? 0
        }
        /// The window every tab served here sits in. Nil when they are spread over several.
        package var window: Int? {
            let found = Set(([row] + frames).flatMap(\.uses).map(\.window))
            return found.count == 1 ? found.first : nil
        }
    }

    /// One Chrome window with every tab in it, loaded or not, in tab strip order.
    package struct Window: Sendable, Identifiable {
        /// Counted from 1 in the order the reports list them. The same number `Use.window` carries.
        package let id: Int
        package let tabs: [TabReport.Tab]
        /// The ID Chrome gives the window, which requests about it carry.
        package var chromeID: Int { tabs.first?.window ?? -1 }
        /// The tab showing in it.
        package var front: TabReport.Tab? { tabs.first(where: \.active) ?? tabs.first }
        /// When any tab in it was last looked at.
        package var lastUsed: Date? {
            let latest = tabs.map(\.lastAccessed).max() ?? 0
            return latest > 0 ? Date(timeIntervalSince1970: latest / 1000) : nil
        }
        /// Its sites, the most common first.
        package var hosts: [String] {
            let counts = Dictionary(grouping: tabs.map(\.host).filter { !$0.isEmpty && !$0.hasSuffix(":") }) { $0 }.mapValues(\.count)
            return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
        }
    }

    /// The footprint of the renderers that serve this window's tabs and no other window's.
    /// Read from a table made once in `init`. Asking each group for its window cost a set per group per window.
    package func bytes(in window: Window) -> UInt64 { windowBytes[window.id] ?? 0 }

    /// The footprint each window holds alone, by `Window.id`.
    private let windowBytes: [Int: UInt64]

    /// Renderers serving at least one reported tab, largest first.
    package let rows: [Row]
    /// The same renderers gathered by tab, largest total first. A frame renderer that
    /// serves several tabs, or whose tab's own page has no row, stays a group of its own.
    package let groups: [Group]
    package let extensions: [ProcessNode]
    /// Renderers no report names: workers, spare and preloaded processes, private
    /// windows, and profiles without the extension.
    package let unnamed: [ProcessNode]
    /// One process behind `support`: the browser itself or one of its helpers.
    package struct Part: Sendable, Identifiable {
        package let id: ProcessID
        package let name: String
        package let bytes: UInt64
        package let cpu: Double?
        /// What it does, where a short honest answer exists.
        package let note: String?
    }

    /// The browser itself with its GPU, network and utility helpers.
    package let support: UInt64
    /// The processes that make up `support`, largest first.
    package let parts: [Part]
    package let unloaded: [TabReport.Tab]
    package let windows: [Window]
    /// Chrome's IDs of the windows that are resting. Their tabs are all unloaded.
    package let resting: Set<Int>
    package let tabs: Int
    /// Tabs in profiles whose extension can show them in Chrome.
    package let showable: Set<Int>
    /// Tabs in profiles whose extension can at least show one, whatever its version.
    package let reachable: Set<Int>
    /// The loaded ones among them, which that extension can unload.
    package let unloadable: Set<Int>
    /// True when a reporting profile still runs an extension that can only report.
    package let outdated: Bool
    package var connected: Bool { tabs > 0 }

    /// Later reports win when two list the same tab. Tab IDs are unique within a browser.
    package init(browser: ProcessNode, reports: [TabReport]) {
        var latest = [Int: TabReport.Tab]()
        for tab in reports.flatMap(\.tabs) { latest[tab.id] = tab }
        // Profiles report in turn, so the order they arrive in changes every sweep. Chrome's own window
        // IDs grow as windows open, and a tab's place in its strip only moves when the user moves it.
        let all = latest.values.sorted { ($0.window, $0.index, $0.id) < ($1.window, $1.index, $1.id) }
        var numbers = [Int: Int]()
        for tab in all where numbers[tab.window] == nil { numbers[tab.window] = numbers.count + 1 }
        windows = Dictionary(grouping: all) { numbers[$0.window] ?? 0 }
            .map { Window(id: $0.key, tabs: $0.value) }.sorted { $0.id < $1.id }

        var uses = [Int32: [Use]]()
        for tab in all {
            for process in tab.procs {
                uses[process.id, default: []].append(
                    Use(tab: tab, window: numbers[tab.window] ?? 0, kind: process.kind, hosts: process.hosts))
            }
        }
        let largest: (ProcessNode, ProcessNode) -> Bool = {
            $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes
        }
        var rows = [Row]()
        var unnamed = [ProcessNode]()
        for node in browser.children.filter({ $0.chromeRole == .renderer }).sorted(by: largest) {
            if let client = node.chromeClient, let found = uses[client] {
                rows.append(Row(node: node, uses: found.sorted { $0.main && !$1.main }))
            } else {
                unnamed.append(node)
            }
        }
        self.rows = rows
        self.unnamed = unnamed
        var home = [Int: ProcessID]()
        for row in rows { for page in row.pages { home[page.tab.id] = row.id } }
        var guests = [ProcessID: [Row]]()
        var hosted = Set<ProcessID>()
        for row in rows where row.pages.isEmpty {
            let owners = Set(row.uses.map(\.tab.id))
            guard owners.count == 1, let owner = owners.first.flatMap({ home[$0] }) else { continue }
            guests[owner, default: []].append(row)
            hosted.insert(row.id)
        }
        groups = rows.filter { !hosted.contains($0.id) }.map { Group(row: $0, frames: guests[$0.id] ?? []) }
            .sorted { $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes }
        windowBytes = groups.reduce(into: [:]) { totals, group in
            if let window = group.window { totals[window, default: 0] += group.bytes }
        }
        extensions = browser.children.filter { $0.chromeRole == .extensions }.sorted(by: largest)
        let renderers = (rows.map(\.node) + unnamed + extensions).reduce(UInt64(0)) { $0 + $1.bytes }
        support = browser.bytes > renderers ? browser.bytes - renderers : 0
        // Nodes carry their descendants. The browser's own share is what its children leave.
        let helpers = browser.children.filter { $0.chromeRole != .renderer && $0.chromeRole != .extensions }
        let own = browser.children.reduce(browser.bytes) { $0 - min($0, $1.bytes) }
        let busy = browser.cpu.map { max(0, $0 - browser.children.compactMap(\.cpu).reduce(0, +)) }
        parts = ([Part(id: browser.id, name: "Browser", bytes: own, cpu: busy,
                       note: "Keeps track of every tab, window, profile and extension")]
            + helpers.map { node in
                let note: String? = switch (node.chromeRole, node.name) {
                case (.gpu, _): "Draws every window and decodes video"
                case (.network, _): "Handles all connections and downloads"
                case (_, "Tracing service"): "Runs only while something records a performance trace"
                default: nil
                }
                return Part(id: node.id, name: node.name, bytes: node.bytes, cpu: node.cpu, note: note)
            }).sorted { $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes }
        unloaded = all.filter(\.discarded)
        resting = Set(reports.flatMap { $0.resting ?? [] }.map(\.window))
        tabs = all.count
        showable = Set(reports.filter(\.acts).flatMap(\.tabs).map(\.id))
        reachable = Set(reports.filter(\.shows).flatMap(\.tabs).map(\.id))
        unloadable = showable.intersection(all.filter { !$0.discarded }.map(\.id))
        outdated = reports.contains { !$0.acts }
    }
}

extension TabMemory.Row {
    private var hosts: [String] {
        var seen = [String]()
        for host in uses.flatMap(\.hosts) where !seen.contains(host) { seen.append(host) }
        return seen
    }

    package var title: String {
        let pages = pages
        if pages.count == 1 { return pages[0].tab.name }
        if pages.count > 1 {
            let sites = Set(pages.map(\.tab.host))
            return (sites.count == 1 && sites.first?.isEmpty == false ? sites.first! : "Shared renderer") + " · \(pages.count) tabs"
        }
        let label = uses.allSatisfy { $0.kind == "prerender" } ? "Preloaded page" : "Embedded frames"
        guard let first = hosts.first else { return label }
        return label + " · " + first + (hosts.count > 1 ? " +\(hosts.count - 1)" : "")
    }

    package var detail: String {
        let pages = pages
        let guests = uses.count - pages.count
        if pages.count == 1 {
            let page = pages[0]
            var parts = [page.tab.host.isEmpty ? "Window \(page.window)" : page.tab.host]
            if page.tab.active { parts.append("Active") }
            if page.tab.audible { parts.append("Playing audio") }
            if page.tab.frozen { parts.append("Frozen") }
            if guests > 0 { parts.append("also frames in \(guests) other " + (guests == 1 ? "tab" : "tabs")) }
            return parts.joined(separator: " · ")
        }
        if pages.count > 1 { return "One process. It ends when the last of these tabs is unloaded or closed." }
        return uses.count == 1 ? "in " + uses[0].tab.name : "in \(uses.count) tabs"
    }

    package func matches(_ query: String) -> Bool {
        query.isEmpty || query == String(node.id.pid) || uses.contains { use in
            query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
                use.tab.title.localizedCaseInsensitiveContains(word) || use.tab.host.localizedCaseInsensitiveContains(word)
                    || use.hosts.contains { $0.localizedCaseInsensitiveContains(word) }
            }
        }
    }
}
