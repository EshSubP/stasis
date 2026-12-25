import AppKit
import ProcessKit
import SwiftUI

/// One running app, with what macOS knows about it.
struct AppEntry: Identifiable {
    enum Kind { case open, background, system }

    let app: AppGroup
    let kind: Kind
    let title: String
    let running: NSRunningApplication?
    let front: Bool
    /// Stasis, or what launched it.
    let own: Bool
    var id: String { app.id }
    var selectable: Bool { kind != .system && !own }
    /// A terminal emulator. Whatever runs in its tabs ends when it quits.
    var isTerminal: Bool {
        ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
         "org.alacritty", "com.github.wez.wezterm"].contains(running?.bundleIdentifier ?? "")
    }

    /// Every app among these process trees, largest first.
    static func all(_ roots: [ProcessNode]) -> [AppEntry] {
        let running = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return AppCatalog.groups(roots).map { app in
            let mains = app.main.compactMap { running[$0.id.pid] }
            let regular = mains.first { $0.activationPolicy == .regular }
            return AppEntry(app: app, kind: app.system ? .system : (regular == nil ? .background : .open),
                            title: (regular ?? mains.first)?.localizedName ?? app.name, running: regular ?? mains.first,
                            front: front != nil && app.main.contains { $0.id.pid == front },
                            own: app.roots.contains { node in Reclaim.own.contains(where: node.contains(pid:)) })
        }
    }
}

/// One row per app, grouped by how it runs, with a way to quit what is not needed.
struct ApplicationsView: View {
    let roots: [ProcessNode]
    let updated: Date
    @Binding var expanded: Set<ProcessID>

    @Environment(Reclaimer.self) private var reclaimer
    @State private var query = ""
    @State private var open = Set<String>()
    @State private var selected = Set<String>()
    @State private var showSystem = false
    /// The row order while the pointer is over the list, so a row never moves under a click.
    @State private var held: [String]?
    @FocusState private var searching: Bool

    private typealias Entry = AppEntry
    private typealias Kind = AppEntry.Kind

    private let checkWidth: CGFloat = 20
    private let actionWidth: CGFloat = 88
    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func entries() -> [Entry] {
        let list = AppEntry.all(roots)
        guard let held else { return list }
        let rank = Dictionary(held.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return list.enumerated().sorted {
            (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset)
        }.map(\.element)
    }

    var body: some View {
        let all = entries()
        // Keep the split view's minimum height independent of the app list.
        return GeometryReader { bounds in
            content(all).frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
        }
        .background { Button("Find") { searching = true }.keyboardShortcut("f").hidden() }
    }

    private func content(_ all: [Entry]) -> some View {
        let shown = all.filter { entry in
            filter.isEmpty || entry.title.localizedCaseInsensitiveContains(filter)
                || entry.app.roots.contains { $0.matches(filter) }
        }
        let system = shown.filter { $0.kind == .system }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Applications").font(.largeTitle.bold()).lineLimit(1)
                    Text(subtitle(all)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Filter apps", text: $query).textFieldStyle(.plain).focused($searching)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear filter")
                    }
                }
                .padding(7).frame(width: 205)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }.padding(.bottom, 16)
            HStack(spacing: 12) {
                Text("App").frame(maxWidth: .infinity, alignment: .leading)
                Text("CPU").frame(width: 68, alignment: .trailing)
                Text("Memory").frame(width: 86, alignment: .trailing)
                Color.clear.frame(width: actionWidth, height: 1)
            }.font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 9)
            Divider()
            if all.isEmpty {
                ContentUnavailableView("No apps running", systemImage: "square.grid.2x2",
                                       description: Text("Checking again every two seconds."))
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: filter)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        section("Open", shown.filter { $0.kind == .open })
                        section("In the background", shown.filter { $0.kind == .background })
                        if !system.isEmpty {
                            heading("macOS", system, toggles: true)
                            if showSystem || !filter.isEmpty { rows(system) }
                        }
                    }.remembersScroll()
                }
                .onHover { inside in held = inside ? entries().map(\.id) : nil }
            }
            Divider()
            footer(all.filter { $0.selectable && selected.contains($0.id) && reclaimer.progress(of: $0.app, at: updated) == nil })
        }
        .padding(.horizontal, 24).padding(.top, 12)
    }

    private func subtitle(_ all: [Entry]) -> String {
        func part(_ kind: Kind, _ label: String) -> String? {
            let rows = all.filter { $0.kind == kind }
            guard !rows.isEmpty else { return nil }
            return "\(rows.count) \(label) · \(memoryLabel(rows.reduce(0) { $0 + $1.app.bytes }))"
        }
        let parts = [part(.open, "open"), part(.background, "in the background")].compactMap { $0 }
        return parts.isEmpty ? "Apps and their helpers" : parts.joined(separator: " · ")
    }

    @ViewBuilder private func section(_ title: String, _ list: [Entry]) -> some View {
        if !list.isEmpty {
            heading(title, list, toggles: false)
            rows(list)
        }
    }

    private func heading(_ title: String, _ list: [Entry], toggles: Bool) -> some View {
        let choices = Set(list.filter(\.selectable).map(\.id))
        let full = !choices.isEmpty && choices.isSubset(of: selected)
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                if toggles {
                    Button { showSystem.toggle() } label: {
                        Image(systemName: showSystem || !filter.isEmpty ? "chevron.down" : "chevron.right")
                            .font(.caption.bold()).frame(width: checkWidth, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!filter.isEmpty)
                        .accessibilityLabel(showSystem ? "Hide macOS apps" : "Show macOS apps")
                }
                Text(title).font(.subheadline.weight(.semibold))
                Text("\(list.count)").font(.subheadline).foregroundStyle(.secondary)
                if !choices.isEmpty {
                    Button(full ? "Deselect All" : "Select All") {
                        if full { selected.subtract(choices) } else { selected.formUnion(choices) }
                    }.buttonStyle(.link).font(.caption)
                }
                if toggles { Text("Runs as part of macOS").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 68, height: 1)
            Text(memoryLabel(list.reduce(0) { $0 + $1.app.bytes })).foregroundStyle(.secondary)
                .frame(width: 86, alignment: .trailing)
            Color.clear.frame(width: actionWidth, height: 1)
        }
        .monospacedDigit().frame(height: 38).padding(.top, 6)
    }

    @ViewBuilder private func rows(_ list: [Entry]) -> some View {
        ForEach(list) { entry in
            row(entry)
            if open.contains(entry.id) {
                // The same process rows as every other group, inset under the app.
                HStack(spacing: 12) {
                    VStack(spacing: 0) {
                        ForEach(entry.app.roots) { ProcessRow(node: $0, depth: 1, query: "", expanded: $expanded) }
                    }.padding(.leading, checkWidth + 8)
                    Color.clear.frame(width: actionWidth, height: 1)
                }.padding(.bottom, 6)
            }
            Divider()
        }
    }

    private func row(_ entry: Entry) -> some View {
        let app = entry.app
        let progress = reclaimer.progress(of: app, at: updated)
        let shown = open.contains(app.id)
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                if entry.selectable {
                    Toggle("Select \(entry.title)", isOn: Binding(get: { selected.contains(app.id) }, set: { on in
                        if on { selected.insert(app.id) } else { selected.remove(app.id) }
                    })).toggleStyle(.checkbox).labelsHidden().frame(width: checkWidth)
                } else {
                    Color.clear.frame(width: checkWidth, height: 1)
                }
                Button {
                    if shown { open.remove(app.id) } else { open.insert(app.id) }
                } label: {
                    Image(systemName: shown ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 16, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(shown ? "Collapse \(entry.title)" : "Expand \(entry.title)")
                Image(nsImage: entry.running?.icon ?? AppIcons.icon(app.id)).resizable().interpolation(.high)
                    .frame(width: 26, height: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                    Text(detail(entry, progress)).font(.caption).lineLimit(1)
                        .foregroundStyle(progress == .stuck ? Color.orange : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(app.cpu.map { String(format: "%.1f%%", $0) } ?? "—").frame(width: 68, alignment: .trailing)
            Text(memoryLabel(app.bytes)).frame(width: 86, alignment: .trailing)
            HStack {
                if !entry.selectable {
                    EmptyView()
                } else if progress == .quitting {
                    ProgressView().controlSize(.small).accessibilityLabel("Quitting \(entry.title)")
                } else if progress == .stuck {
                    Button("Force Quit") { reclaimer.request = .force(app, title: entry.title) }
                        .controlSize(.small).help("End \(entry.title) at once. Unsaved changes are lost.")
                } else {
                    Button("Quit") {
                        reclaimer.quit([app])
                        selected.remove(app.id)
                    }
                    .controlSize(.small).accessibilityLabel("Quit \(entry.title)")
                    .help(app.main.isEmpty ? "Send this helper a stop signal. macOS may start it again."
                          : "Ask \(entry.title) to close, as with Command–Q. It can ask you to save first.")
                }
            }.frame(width: actionWidth, alignment: .trailing)
        }
        .monospacedDigit().frame(height: 46).contentShape(Rectangle())
        .help(entry.own ? app.id + "\nStasis runs from here, so it stays open." : app.id)
    }

    private func detail(_ entry: Entry, _ progress: Reclaimer.Progress?) -> String {
        if progress == .stuck { return "Still open. It may be asking you to save." }
        if progress == .quitting { return "Quitting…" }
        var parts = [String]()
        if entry.front {
            parts.append("In front")
        } else if let used = (entry.running?.processIdentifier).flatMap({ reclaimer.lastUsed[$0] }),
                  updated.timeIntervalSince(used) >= 60 {
            parts.append("used " + Duration.seconds(updated.timeIntervalSince(used)).formatted(
                .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1)) + " ago")
        } else if entry.running?.isHidden == true {
            parts.append("Hidden")
        }
        parts.append(entry.app.count == 1 ? "1 process" : "\(entry.app.count) processes")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func footer(_ chosen: [Entry]) -> some View {
        if chosen.isEmpty {
            HStack {
                Label("Quit asks the app to close, so it can save first", systemImage: "power")
                Spacer()
                Text("Each process is counted once")
                Spacer()
                Text("Updated \(updated, format: .dateTime.hour().minute().second())").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 15)
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(chosen.count) selected · \(memoryLabel(chosen.reduce(0) { $0 + $1.app.bytes }))")
                        .fontWeight(.semibold).monospacedDigit()
                    Text("Footprint counts compressed memory, so somewhat less RAM comes back.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Clear") { selected.removeAll() }
                Button(chosen.count == 1 ? "Quit Selected" : "Quit Selected…") {
                    if chosen.count == 1 { reclaimer.quit(chosen.map(\.app)) }
                    else { reclaimer.request = .quit(chosen.map(\.app)) }
                }.buttonStyle(.borderedProminent)
            }.padding(.vertical, 10)
        }
    }
}
