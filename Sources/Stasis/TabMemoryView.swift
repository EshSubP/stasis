import AppKit
import ChromeKit
import ProcessKit
import SwiftUI

/// Chrome renderers ranked by memory and named by the tabs they serve.
/// Every number is one process's measured footprint, shown once.
struct TabMemoryView: View {
    let browsers: [ProcessNode]
    let feed: TabFeed
    let updated: Date

    @State private var query = ""
    @State private var open = Set<String>()
    @State private var selected: ProcessID?
    @State private var ready = TabMapSetup.installed
    @State private var setupError: String?
    /// Lists tabs under the window they sit in, so a whole window can be unloaded at once.
    @AppStorage("chromeTabsByWindow") private var byWindow = false
    @FocusState private var searching: Bool

    private var browser: ProcessNode? { browsers.first { $0.id == selected } ?? browsers.first }
    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let memory = browser.map { TabMemory(browser: $0, reports: feed.reports(browser: $0.id.pid, now: updated)) }
        // Keep the split view's minimum height independent of the tab list.
        return GeometryReader { bounds in
            content(memory).frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
        }
        .background { Button("Find") { searching = true }.keyboardShortcut("f").hidden() }
        .onAppear { feed.live = true; ready = TabMapSetup.installed }
        .onDisappear { feed.live = false }
    }

    private func content(_ memory: TabMemory?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Chrome Tabs").font(.largeTitle.bold()).lineLimit(1)
                    Text(subtitle(memory)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if browsers.count > 1 {
                    Picker("Browser", selection: Binding(get: { browser?.id }, set: { selected = $0 })) {
                        ForEach(browsers) { Text("PID \(String($0.id.pid))").tag(Optional($0.id)) }
                    }.labelsHidden().fixedSize()
                }
                if memory?.connected == true {
                    Picker("Group", selection: $byWindow) {
                        Text("By Memory").tag(false)
                        Text("By Window").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("By Window lists each window with its tabs, and can unload a whole window")
                }
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField(memory?.connected == true ? "Filter tabs" : "Filter by PID", text: $query).textFieldStyle(.plain).focused($searching)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear filter")
                    }
                }
                .padding(7).frame(width: 205)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }.padding(.bottom, 16)
            if let browser, let memory {
                if !memory.connected {
                    setup.padding(.bottom, 14)
                } else if memory.outdated {
                    notice("Stasis Tab Map needs one more reload",
                           "Quit and reopen Chrome, or click the reload arrow on Stasis Tab Map at chrome://extensions in each profile. After this it keeps itself up to date.") {
                        EmptyView()
                    }.padding(.bottom, 14)
                }
                HStack(spacing: 12) {
                    Text(memory.connected ? "Tab" : "Process").frame(maxWidth: .infinity, alignment: .leading)
                    Text("CPU").frame(width: 68, alignment: .trailing)
                    Text("Memory").frame(width: 86, alignment: .trailing)
                    if !memory.showable.isEmpty { Color.clear.frame(width: actionWidth, height: 1) }
                }.font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 9)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) { list(memory, browser: browser) }.remembersScroll()
                }
            } else {
                ContentUnavailableView("Chrome isn’t running", systemImage: "globe",
                                       description: Text("Open Google Chrome to see its tabs by memory."))
            }
            Divider()
            HStack {
                if memory?.showable.isEmpty == false {
                    Label("Unload keeps the tab in Chrome", systemImage: "moon.zzz")
                } else {
                    Label("Read only", systemImage: "eye")
                }
                Spacer()
                Text("Each process is counted once")
                Spacer()
                Text("Updated \(updated, format: .dateTime.hour().minute().second())").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 15)
        }
        .padding(.horizontal, 24).padding(.top, 12)
    }

    private func subtitle(_ memory: TabMemory?) -> String {
        guard let browser, let memory else { return "Google Chrome" }
        guard memory.connected else { return "Google Chrome · \(memoryLabel(browser.bytes))" }
        let named = memory.rows.reduce(UInt64(0)) { $0 + $1.node.bytes }
        return "\(memory.tabs) tabs · \(memoryLabel(named)) in \(memory.rows.count) tab processes · \(memoryLabel(browser.bytes)) in all"
    }

    private var setup: some View {
        notice(ready ? "Load Stasis Tab Map in Chrome" : "Name these processes by tab",
               setupError ?? (ready
                ? "Open chrome://extensions, turn on Developer mode, choose Load unpacked and pick the folder. Names appear within 30 seconds, or at once when you click the extension’s icon."
                : "A small Chrome extension tells Stasis which process each tab uses. Titles and hostnames stay on this Mac."),
               failed: setupError != nil) {
            if ready {
                Button("Show Folder") { NSWorkspace.shared.activateFileViewerSelecting([TabMapSetup.folder]) }
            } else {
                Button("Set Up") {
                    do {
                        try TabMapSetup.install()
                        setupError = nil
                        ready = true
                        NSWorkspace.shared.activateFileViewerSelecting([TabMapSetup.folder])
                    } catch { setupError = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func notice(_ title: String, _ text: String, failed: Bool = false,
                        @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "puzzlepiece.extension").foregroundStyle(Color.accentColor).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(text).font(.callout).foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            button()
        }
        .padding(12).background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
    }

    /// What a row's buttons would do. A row for one tab can show it. Unload covers its background tabs.
    private struct Actions {
        let browser: ProcessNode
        var show: Int?
        var reloads = false
        var unload = Set<Int>()
        var busy = false
        var help = ""
        /// The row stands for a window, not one tab.
        var window = false
    }

    private let actionWidth: CGFloat = 96

    /// Chrome keeps the tab showing in each window, so only background tabs can be unloaded.
    private func actions(_ uses: [TabMemory.Use], in memory: TabMemory, browser: ProcessNode) -> Actions? {
        guard !memory.showable.isEmpty else { return nil }
        var result = Actions(browser: browser)
        let owners = Set(uses.map(\.tab.id))
        if owners.count == 1, let only = owners.first, memory.showable.contains(only) { result.show = only }
        let pages = uses.filter { $0.main && memory.unloadable.contains($0.tab.id) }
        guard !pages.isEmpty else { return result }
        result.unload = Set(pages.filter { !$0.tab.active }.map(\.tab.id))
        let showing = pages.count - result.unload.count
        if result.unload.isEmpty {
            result.help = pages.count == 1
                ? "This tab is showing in its window. Chrome only unloads background tabs."
                : "These tabs are showing in their windows. Chrome only unloads background tabs."
            return result
        }
        result.help = result.unload.count == 1
            ? "Chrome frees this tab’s memory and keeps the tab. It loads again when you open it. Text typed into the page is lost."
            : "Chrome frees these \(result.unload.count) tabs and keeps them in their windows. They load again when opened. Text typed into the pages is lost."
        if showing > 0 { result.help += " \(showing) showing in a window " + (showing == 1 ? "stays" : "stay") + " loaded." }
        result.busy = !feed.unloading(browser: browser.id.pid).isDisjoint(with: result.unload)
        return result
    }

    /// A window's buttons: bring it forward, or unload every background tab in it.
    private func actions(_ window: TabMemory.Window, in memory: TabMemory, browser: ProcessNode) -> Actions? {
        guard !memory.showable.isEmpty else { return nil }
        var result = Actions(browser: browser, window: true)
        result.show = window.tabs.first { $0.active && memory.showable.contains($0.id) }?.id
        let loaded = window.tabs.filter { memory.unloadable.contains($0.id) }
        guard !loaded.isEmpty else { return result }
        result.unload = Set(loaded.filter { !$0.active }.map(\.id))
        if result.unload.isEmpty {
            result.help = "Only the tab showing in this window is loaded. Chrome only unloads background tabs."
            return result
        }
        result.help = (result.unload.count == 1 ? "Chrome frees the 1 background tab in this window and keeps it there. It loads"
                       : "Chrome frees the \(result.unload.count) background tabs in this window and keeps them there. They load")
            + " again when opened. Text typed into the pages is lost. The tab showing stays loaded."
        result.busy = !feed.unloading(browser: browser.id.pid).isDisjoint(with: result.unload)
        return result
    }

    private func detail(_ window: TabMemory.Window) -> String {
        var parts = [window.tabs.count == 1 ? "1 tab" : "\(window.tabs.count) tabs"]
        let asleep = window.tabs.filter(\.discarded).count
        if asleep == window.tabs.count { parts.append("all unloaded") } else if asleep > 0 { parts.append("\(asleep) unloaded") }
        if let showing = window.tabs.first(where: \.active) { parts.append("showing " + showing.name) }
        return parts.joined(separator: " · ")
    }

    /// The icon shared by every page on a row, if there is exactly one.
    private func site(_ row: TabMemory.Row) -> String? {
        let keys = Set((row.pages.isEmpty ? row.uses : row.pages).map { $0.tab.icon ?? "" })
        return keys.count == 1 ? keys.first : nil
    }

    @ViewBuilder private func list(_ memory: TabMemory, browser: ProcessNode) -> some View {
        let groups = memory.groups.filter { $0.matches(filter) }
        let loose = memory.unnamed.filter { filter.isEmpty || filter == String($0.id.pid) }
        let kept = feed.kept(browser: browser.id.pid)
        let spaced = !memory.showable.isEmpty
        if byWindow && filter.isEmpty && memory.connected {
            // A row per window. Its tabs show only once it is opened, so the list stays a list of windows.
            // Every process still appears once: under its window, or below when its tabs span several.
            ForEach(memory.windows) { window in
                // In tab strip order, which holds still. By Memory is the ranked view.
                let mine = groups.filter { $0.window == window.id }
                    .sorted { $0.position == $1.position ? $0.id.pid < $1.id.pid : $0.position < $1.position }
                let load = mine.compactMap(\.cpu)
                let key = "window \(window.id)"
                line(icon: "macwindow", title: "Window \(window.id)", detail: detail(window),
                     cpu: load.isEmpty ? nil : load.reduce(0, +), bytes: mine.isEmpty ? nil : mine.reduce(0) { $0 + $1.bytes },
                     toggle: mine.isEmpty ? nil : key, actions: actions(window, in: memory, browser: browser), spaced: spaced)
                Divider()
                if open.contains(key) {
                    ForEach(mine) { tabRows($0, in: memory, browser: browser, kept: kept, spaced: spaced, base: 1) }
                }
            }
            let spread = groups.filter { $0.window == nil }
            if !spread.isEmpty {
                let load = spread.compactMap(\.cpu)
                line(icon: "square.on.square", title: "In several windows · \(spread.count)",
                     detail: "Processes that serve tabs in more than one window",
                     cpu: load.isEmpty ? nil : load.reduce(0, +), bytes: spread.reduce(0) { $0 + $1.bytes },
                     toggle: "several windows", spaced: spaced)
                Divider()
                if open.contains("several windows") {
                    ForEach(spread) { tabRows($0, in: memory, browser: browser, kept: kept, spaced: spaced, base: 1) }
                }
            }
        } else {
            ForEach(groups) { tabRows($0, in: memory, browser: browser, kept: kept, spaced: spaced, base: 0) }
        }
        if !memory.connected {
            ForEach(loose) { node in
                line(icon: "macwindow", title: "Renderer", detail: "PID \(String(node.id.pid))", node: node, spaced: spaced)
                Divider()
            }
        } else if groups.isEmpty && !filter.isEmpty {
            ContentUnavailableView.search(text: filter).padding(.top, 30)
        }
        if filter.isEmpty {
            if memory.connected && !memory.unnamed.isEmpty {
                bucket("Not in a named tab", "gearshape.2", memory.unnamed, spaced: spaced,
                       note: "Workers, preloaded pages, private windows and profiles without the extension")
            }
            if !memory.extensions.isEmpty {
                bucket("Extensions", "puzzlepiece.extension", memory.extensions, spaced: spaced, note: nil)
            }
            let load = memory.parts.compactMap(\.cpu)
            line(icon: "cpu", title: "Browser, GPU and network", detail: "Shared by every tab",
                 cpu: load.isEmpty ? nil : load.reduce(0, +), bytes: memory.support, toggle: "support", spaced: spaced)
            if open.contains("support") {
                ForEach(memory.parts) { part in
                    line(icon: nil, title: part.name, detail: part.note, cpu: part.cpu, bytes: part.bytes, depth: 1,
                         help: "PID \(part.id.pid)", spaced: spaced)
                }
            }
            Divider()
            if !memory.unloaded.isEmpty {
                let count = memory.unloaded.count
                line(icon: "moon.zzz", title: "\(count) unloaded " + (count == 1 ? "tab" : "tabs"),
                     detail: "Chrome released their memory. They reload when opened.", toggle: "unloaded", spaced: spaced)
                if open.contains("unloaded") {
                    ForEach(memory.unloaded) { tab in
                        line(icon: "globe", site: tab.icon, title: tab.name, detail: tab.host, depth: 1,
                             actions: memory.showable.contains(tab.id) ? Actions(browser: browser, show: tab.id, reloads: true) : nil,
                             spaced: spaced)
                    }
                }
                Divider()
            }
        }
    }

    /// One tab process with what opens under it. `base` indents it under a window.
    @ViewBuilder private func tabRows(_ group: TabMemory.Group, in memory: TabMemory, browser: ProcessNode, kept: Set<Int>,
                                      spaced: Bool, base: Int) -> some View {
        let row = group.row
        let key = "row \(row.id.pid)"
        let lists = row.pages.count != 1 && row.uses.count > 1
        let expands = lists || !group.frames.isEmpty
        // With frame renderers attached, the row shows the tab's whole footprint.
        line(icon: icon(row), site: site(row), title: row.title, detail: detail(group, kept: kept),
             cpu: group.cpu, bytes: group.bytes, depth: base, toggle: expands ? key : nil, help: "Renderer PID \(row.id.pid)",
             actions: actions(row.uses, in: memory, browser: browser), spaced: spaced)
        if expands && open.contains(key) {
            if lists {
                ForEach(row.uses) { use in
                    line(icon: "globe", site: use.tab.icon, title: use.tab.name, detail: place(use, kept: kept), depth: base + 1,
                         actions: actions([use], in: memory, browser: browser), spaced: spaced)
                }
            }
            if !group.frames.isEmpty {
                line(icon: "macwindow", title: row.pages.count == 1 ? "Page" : "Pages", detail: nil, node: row.node,
                     depth: base + 1, spaced: spaced)
                ForEach(group.frames) { frame in
                    line(icon: "rectangle.split.3x1", title: frame.title, detail: row.pages.count == 1 ? nil : frame.detail,
                         node: frame.node, depth: base + 1, spaced: spaced)
                }
            }
        }
        Divider()
    }

    @ViewBuilder private func bucket(_ title: String, _ icon: String, _ nodes: [ProcessNode], spaced: Bool,
                                     note: String?) -> some View {
        let cpu = nodes.compactMap(\.cpu)
        line(icon: icon, title: "\(title) · \(nodes.count)", detail: note, cpu: cpu.isEmpty ? nil : cpu.reduce(0, +),
             bytes: nodes.reduce(0) { $0 + $1.bytes }, toggle: title, spaced: spaced)
        if open.contains(title) {
            ForEach(nodes) { line(icon: nil, title: "PID \(String($0.id.pid))", detail: nil, node: $0, depth: 1, spaced: spaced) }
        }
        Divider()
    }

    private func icon(_ row: TabMemory.Row) -> String {
        switch row.pages.count {
        case 0: "rectangle.split.3x1"
        case 1: row.pages[0].tab.audible ? "speaker.wave.2" : "macwindow"
        default: "square.on.square"
        }
    }

    private func detail(_ group: TabMemory.Group, kept: Set<Int>) -> String {
        let row = group.row
        let extra = group.frames.isEmpty ? nil
            : "\(group.frames.count) frame " + (group.frames.count == 1 ? "process" : "processes")
        guard row.pages.count == 1 else { return [row.detail, extra].compactMap { $0 }.joined(separator: " ") }
        let tab = row.pages[0].tab
        return ([row.detail] + [extra, idle(tab), kept.contains(tab.id) ? "Chrome kept it loaded" : nil].compactMap { $0 })
            .joined(separator: " · ")
    }

    private func place(_ use: TabMemory.Use, kept: Set<Int>) -> String {
        var parts = ["Window \(use.window)"]
        if !use.main { parts.append(use.kind == "prerender" ? "preloaded" : "embedded frame") }
        if use.tab.active { parts.append("Active") }
        if let idle = idle(use.tab) { parts.append(idle) }
        if use.main && kept.contains(use.tab.id) { parts.append("Chrome kept it loaded") }
        return parts.joined(separator: " · ")
    }

    private func idle(_ tab: TabReport.Tab) -> String? {
        let seconds = updated.timeIntervalSince1970 - tab.lastAccessed / 1000
        guard !tab.active, tab.lastAccessed > 0, seconds >= 60 else { return nil }
        return "used " + Duration.seconds(seconds).formatted(
            .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1)) + " ago"
    }

    private func line(icon: String?, site: String? = nil, title: String, detail: String?, node: ProcessNode,
                      depth: Int = 0, toggle: String? = nil, actions: Actions? = nil, spaced: Bool = false) -> some View {
        line(icon: icon, site: site, title: title, detail: detail, cpu: node.cpu, bytes: node.bytes, depth: depth,
             toggle: toggle, help: "Renderer PID \(node.id.pid)", actions: actions, spaced: spaced)
    }

    private func line(icon: String?, site: String? = nil, title: String, detail: String?, cpu: Double? = nil,
                      bytes: UInt64? = nil, depth: Int = 0, toggle: String? = nil, help: String = "",
                      actions: Actions? = nil, spaced: Bool = false) -> some View {
        let shown = toggle.map(open.contains) ?? false
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                if let toggle {
                    Button {
                        if shown { open.remove(toggle) } else { open.insert(toggle) }
                    } label: {
                        Image(systemName: shown ? "chevron.down" : "chevron.right")
                            .font(.caption.bold()).frame(width: 16, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(shown ? "Collapse \(title)" : "Expand \(title)")
                } else {
                    Color.clear.frame(width: 16, height: 1)
                }
                if let picture = feed.icon(site).flatMap(NSImage.init(data:)) {
                    Image(nsImage: picture).resizable().interpolation(.high).frame(width: 16, height: 16)
                        .frame(width: 22).accessibilityHidden(true)
                } else if let icon {
                    Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(depth == 0 ? .medium : .regular).lineLimit(1).truncationMode(.tail)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.leading, CGFloat(depth) * 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(bytes == nil ? "" : cpu.map { String(format: "%.1f%%", $0) } ?? "—")
                .frame(width: 68, alignment: .trailing)
            Text(bytes.map(memoryLabel) ?? "").frame(width: 86, alignment: .trailing)
            if let actions {
                HStack(spacing: 6) {
                    if let tab = actions.show {
                        Button {
                            feed.show(tab: tab, browser: actions.browser.id.pid)
                            NSRunningApplication(processIdentifier: actions.browser.id.pid)?.activate()
                        } label: {
                            Image(systemName: "arrow.up.forward.app").frame(width: 20, height: 22).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(actions.window ? "Bring this window forward in Chrome"
                              : actions.reloads ? "Show this tab in Chrome. Its page loads again." : "Show this tab in Chrome")
                        .accessibilityLabel("Show \(title) in Chrome")
                    }
                    if actions.busy {
                        ProgressView().controlSize(.small).frame(width: 58).accessibilityLabel("Unloading \(title)")
                    } else if !actions.help.isEmpty {
                        Button("Unload") { feed.unload(tabs: actions.unload, browser: actions.browser.id.pid) }
                            .controlSize(.small).disabled(actions.unload.isEmpty).help(actions.help)
                            .accessibilityLabel("Unload \(title)")
                    } else {
                        Color.clear.frame(width: 58, height: 1)
                    }
                }.frame(width: actionWidth, alignment: .trailing)
            } else if spaced {
                Color.clear.frame(width: actionWidth, height: 1)
            }
        }
        .monospacedDigit().frame(height: depth == 0 ? 46 : 38).contentShape(Rectangle())
        .help(help.isEmpty ? title : title + "\n" + help)
    }
}
