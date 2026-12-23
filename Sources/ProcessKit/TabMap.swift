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

    /// The extension version that can unload and show tabs and sends icons.
    package static let current = 2

    package let session: String
    package let tabs: [Tab]
    /// What this profile's extension speaks. Older ones only report.
    package let version: Int?
    /// PNG site icons by key, base64. Each travels once per connection.
    package var icons: [String: String]?
    package var acts: Bool { version == TabReport.current }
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
    }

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
    package let tabs: Int
    /// Tabs in profiles whose extension can show them in Chrome.
    package let showable: Set<Int>
    /// The loaded ones among them, which that extension can unload.
    package let unloadable: Set<Int>
    /// True when a reporting profile still runs an extension that can only report.
    package let outdated: Bool
    package var connected: Bool { tabs > 0 }

    /// Later reports win when two list the same tab. Tab IDs are unique within a browser.
    package init(browser: ProcessNode, reports: [TabReport]) {
        var latest = [Int: TabReport.Tab]()
        var order = [Int]()
        for tab in reports.flatMap(\.tabs) {
            if latest.updateValue(tab, forKey: tab.id) == nil { order.append(tab.id) }
        }
        let all = order.compactMap { latest[$0] }
        var windows = [Int: Int]()
        for tab in all where windows[tab.window] == nil { windows[tab.window] = windows.count + 1 }

        var uses = [Int32: [Use]]()
        for tab in all {
            for process in tab.procs {
                uses[process.id, default: []].append(
                    Use(tab: tab, window: windows[tab.window] ?? 0, kind: process.kind, hosts: process.hosts))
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
        tabs = all.count
        showable = Set(reports.filter(\.acts).flatMap(\.tabs).map(\.id))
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
