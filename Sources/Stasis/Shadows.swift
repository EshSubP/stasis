import AppKit
import ProcessKit
import SwiftUI

extension Frozen {
    var symbol: String {
        switch kind {
        case .session: "bubble.left.and.text.bubble.right"
        case .command: "terminal"
        case .app: "app.dashed"
        case .window: "macwindow"
        }
    }

    /// The app that opens it again, by name.
    var appName: String { ((app ?? "") as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") }

    /// What kind of thing it is, where the title does not say: "starts over", or "23 tabs · github.com, docs.google.com +2".
    var summary: String? {
        switch kind {
        case .session: return nil
        case .command: return "starts over"
        case .app: return "opens again when woken"
        case .window:
            let pages = pages ?? []
            var sites = [String]()
            for host in pages.map(\.host) where !host.isEmpty && !sites.contains(host) { sites.append(host) }
            let count = pages.count == 1 ? "1 tab" : "\(pages.count) tabs"
            guard !sites.isEmpty else { return count }
            return count + " · " + sites.prefix(2).joined(separator: ", ") + (sites.count > 2 ? " +\(sites.count - 2)" : "")
        }
    }

    /// Where it came from: a folder, an app, or a browser.
    var origin: String {
        switch kind {
        case .session, .command: (directory as NSString).abbreviatingWithTildeInPath
        case .app: ((app ?? "") as NSString).abbreviatingWithTildeInPath
        case .window: "\(appName) window · " + (summary ?? "")
        }
    }

    /// What a tooltip says about it: the command, the app, or the pages of a window by title.
    var hint: String {
        switch kind {
        case .session, .command: return command
        case .app: return app ?? ""
        case .window:
            let titles = (pages ?? []).map { $0.title.isEmpty ? $0.host : $0.title }
            return titles.prefix(14).joined(separator: "\n") + (titles.count > 14 ? "\nand \(titles.count - 14) more" : "")
        }
    }

    /// What Wake does, for a tooltip.
    func wakeHelp(_ terminal: TerminalApp) -> String {
        switch kind {
        case .session: "Opens a \(terminal.rawValue) tab and continues the conversation where it stopped"
        case .command: "Opens a \(terminal.rawValue) tab and runs the command again"
        case .app: "Opens \(title) again"
        case .window where seat == nil: "Builds the window again in \(appName), where it was, with the tab that was showing. The other tabs load when you open them."
        case .window: "Brings the window back in \(appName) with the tab that was showing. The other tabs load when you open them."
        }
    }

    /// What Remove takes away, for the question it asks.
    var removal: String {
        switch kind {
        case .session: "Stasis forgets this shadow and your note, and deletes its copy of the conversation. Claude Code deletes its own copy when it has not been used for a while."
        case .command: "Stasis forgets the command and your note. It can no longer be woken from here."
        case .app: "Stasis forgets that \(title) was resting, and your note. The app itself is not touched."
        case .window where seat == nil: "Stasis forgets this window, the addresses of its tabs and your note. It closed in \(appName) when it rested, so it can no longer be built again from here."
        case .window: "Stasis forgets this window, the addresses of its tabs and your note. If it is still resting in \(appName) it stays there, minimised, and opening any of its tabs wakes it."
        }
    }
}

/// What rests together: the shadows of one project folder, newest first, or one app, or one browser window.
struct ShadowGroup: Identifiable {
    let home: String
    let items: [Frozen]

    var id: String { home }
    var kind: Frozen.Kind { items.first?.kind ?? .session }
    /// Sessions and commands gather under their project. An app or a window stands alone.
    var isProject: Bool { kind == .session || kind == .command }
    var name: String {
        switch kind {
        case .session, .command: ProcessKit.Group.project(home).name
        case .app: items[0].title
        // A window goes by the note it was given, which is what its owner called it.
        case .window: items[0].note.isEmpty ? items[0].title : items[0].note
        }
    }
    var color: Color { isProject ? placeColor(.project(home)) : .gray }
    var bytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
    var latest: Date { items.map(\.frozen).max() ?? .distantPast }

    /// One group per project folder, app or window, the most recently rested first. `projects` are the folders that are running now.
    static func all(_ items: [Frozen], projects: [String]) -> [ShadowGroup] {
        Dictionary(grouping: items) { $0.home(among: projects) }
            .map { ShadowGroup(home: $0.key, items: $0.value.sorted { $0.frozen > $1.frozen }) }
            .sorted { $0.latest == $1.latest ? $0.home < $1.home : $0.latest > $1.latest }
    }
}

private func restingSpan(_ item: Frozen, _ now: Date) -> String {
    Duration.seconds(max(60, now.timeIntervalSince(item.frozen)))
        .formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

/// The outline of what is resting: a project's letter, or the icon of an app or of the browser a window was in.
struct ShadowIcon: View {
    let group: ShadowGroup
    var size: CGFloat = 36
    /// Brighter for a moment, when it has just landed.
    var lit = false

    var body: some View {
        let color = group.color, radius = size * 0.27
        ZStack {
            if !group.isProject, let app = group.items.first?.app {
                Image(nsImage: AppIcons.icon(app)).resizable().interpolation(.high)
                    .saturation(lit ? 1 : 0.2).opacity(lit ? 1 : 0.75).padding(size * 0.11)
            } else {
                Text(group.name.prefix(1).uppercased()).font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(color.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
        .background(color.opacity(lit ? 0.3 : 0.09), in: RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius)
            .strokeBorder(color.opacity(0.8), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3])))
        .accessibilityHidden(true)
    }
}

/// Wakes one shadow or several, and shows when they are on their way in or out.
private struct WakeButton: View {
    let items: [Frozen]
    var small = false

    @Environment(Freezer.self) private var freezer
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]

    var body: some View {
        if items.contains(where: { freezer.stopping[$0.id] != nil }) {
            Text("Settling…").font(.callout).foregroundStyle(.secondary)
                .help("Waiting for it to stop. It can wake once it has.")
        } else if items.contains(where: { freezer.opening.contains($0.id) }) {
            ProgressView().controlSize(.small).accessibilityLabel("Waking")
        } else if items.count == 1 {
            Button("Wake") { freezer.resume(items, in: terminal) }
                .controlSize(small ? .small : .regular)
                .help(items[0].wakeHelp(terminal))
        } else {
            Button("Wake All \(items.count)") { freezer.resume(items, in: terminal) }
                .help("Opens \(items.count) \(terminal.rawValue) tabs, one at a time. Commands start first, then conversations continue.")
        }
    }
}

/// The right-click menu of a shadow, and the question Remove asks.
private struct ShadowMenu: ViewModifier {
    let item: Frozen?
    let showAll: (() -> Void)?

    @Environment(Freezer.self) private var freezer
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    @State private var removing = false

    func body(content: Content) -> some View {
        if let item {
            content
                .contextMenu {
                    Button("Wake") { freezer.resume(item, in: terminal) }
                        .disabled(freezer.stopping[item.id] != nil || freezer.opening.contains(item.id))
                    switch item.kind {
                    case .session, .command:
                        Button("Copy Command") { freezer.copy(item) }
                        Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.directory)) }
                    case .app:
                        Button("Show App in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.app ?? "")])
                        }
                    case .window:
                        Button("Open in Front Window") { freezer.openInFront(item) }
                        Button("Copy Links") { freezer.copy(item) }
                    }
                    if let showAll { Button("Edit Note in Shadows", action: showAll) }
                    Divider()
                    Button("Remove…", role: .destructive) { removing = true }
                }
                .alert("Remove \(item.title)?", isPresented: $removing) {
                    Button("Remove", role: .destructive) { freezer.remove(item) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text(item.removal) }
        } else {
            content
        }
    }
}

/// One shadow as a line: inside a shadow card, or inside the project it came from.
struct ShadowLine: View {
    let item: Frozen
    let updated: Date
    var showAll: (() -> Void)?
    /// Narrow, as in the shelf's popover: the button takes only the room it needs.
    var compact = false

    private var detail: String {
        var parts = ["resting " + restingSpan(item, updated)]
        if let summary = item.summary { parts.append(summary) }
        if !item.note.isEmpty { parts.append("“\(item.note)”") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol).foregroundStyle(.tertiary).frame(width: 22)
            Text(item.title).fontWeight(.medium).foregroundStyle(.secondary).lineLimit(1)
            Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(memoryLabel(item.bytes)).foregroundStyle(.tertiary).monospacedDigit().frame(width: 70, alignment: .trailing)
            WakeButton(items: [item], small: true).frame(width: compact ? nil : 156, alignment: .trailing)
        }
        .padding(.leading, compact ? 12 : 36).padding(.trailing, 12).frame(minHeight: 40)
        .contentShape(Rectangle())
        .help(item.hint)
        .accessibilityElement(children: .contain)
        .modifier(ShadowMenu(item: item, showAll: showAll))
    }
}

/// A project's shadows as one frosted card: the outline of what was running there.
struct ShadowCard: View {
    let group: ShadowGroup
    let updated: Date
    @Binding var open: Set<String>
    var showAll: (() -> Void)?
    /// Narrow, as in the shelf's popover: how long it has rested joins the line under the name.
    var compact = false

    private var many: Bool { group.items.count > 1 }

    private var subtitle: String {
        if let only = group.items.first, !many {
            // An app's name and a window's note are already the heading.
            var parts = group.kind == .app || group.kind == .window && only.note.isEmpty ? [] : [only.title]
            if let summary = only.summary { parts.append(summary) }
            if !only.note.isEmpty, group.kind != .window { parts.append("“\(only.note)”") }
            return parts.joined(separator: " · ")
        }
        let chats = group.items.filter { $0.thread != nil }.count, commands = group.items.count - chats
        var parts = [String]()
        if chats > 0 { parts.append(chats == 1 ? "1 conversation" : "\(chats) conversations") }
        if commands > 0 { parts.append(commands == 1 ? "1 command" : "\(commands) commands") }
        let notes = Set(group.items.map(\.note).filter { !$0.isEmpty })
        if notes.count == 1, let note = notes.first { parts.append("“\(note)”") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let isOpen = many && open.contains(group.id)
        let since = "Resting " + restingSpan(group.items[0], updated)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { open.formSymmetricDifference([group.id]) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12).opacity(many ? 1 : 0)
                        ShadowIcon(group: group)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).font(.system(size: 15, weight: .semibold))
                            Text(compact ? [subtitle, since.lowercased()].filter { !$0.isEmpty }.joined(separator: " · ") : subtitle)
                                .font(.callout).foregroundStyle(.secondary)
                        }.lineLimit(1)
                        Spacer(minLength: 8)
                        if !compact { Text(since).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                        Text(memoryLabel(group.bytes)).fontWeight(.semibold).foregroundStyle(.secondary).monospacedDigit()
                            .frame(width: compact ? nil : 74, alignment: .trailing)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsHitTesting(many)
                .accessibilityLabel("\(group.name), \(subtitle), \(since), \(memoryLabel(group.bytes)) kept free")
                .accessibilityHint(many ? (isOpen ? "Hides its shadows" : "Shows its shadows") : "")
                // Where other rows have their Ask Scout button, so the sizes line up down the list.
                if !compact { Color.clear.frame(width: 30, height: 30) }
                WakeButton(items: group.items).frame(width: compact ? nil : 176, alignment: .trailing)
            }.padding(.horizontal, 12).frame(minHeight: 60)
            if isOpen {
                ForEach(group.items) { item in
                    Divider().padding(.leading, compact ? 12 : 36)
                    ShadowLine(item: item, updated: updated, showAll: showAll, compact: compact)
                }
            }
        }
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .help(group.isProject ? (group.home as NSString).abbreviatingWithTildeInPath : group.items[0].hint)
        .modifier(ShadowMenu(item: many ? nil : group.items.first, showAll: showAll))
    }
}

/// What the last rest did: the receipt after the fact, with the way back.
struct RestOutcome: View {
    let outcome: Freezer.Outcome
    /// The shadows it made that are still resting.
    let made: [Frozen]
    /// Memory in use now.
    let used: UInt64?
    let show: () -> Void

    @Environment(Freezer.self) private var freezer
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]

    private var settling: Bool { made.contains { freezer.stopping[$0.id] != nil } }

    private var detail: String {
        let bytes = memoryLabel(made.reduce(0) { $0 + $1.bytes })
        var text = made.count == 1 ? "Its footprint was \(bytes)." : "\(made.count) shadows, with footprints of \(bytes) in all."
        if settling {
            text += made.count == 1 ? " Waiting for it to stop." : " Waiting for them to stop."
        } else if let before = outcome.usedBefore, let used {
            text += " Memory in use was \(memoryLabel(before)) and is \(memoryLabel(used)) now."
        }
        return text
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.zzz.fill").font(.system(size: 17)).foregroundStyle(.tint)
                .frame(width: 36, height: 36).background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(settling ? "Resting \(outcome.name)…" : "Rested \(outcome.name)").font(.system(size: 15, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }.lineLimit(2)
            Spacer(minLength: 8)
            Button("Show", action: show).buttonStyle(.link).help("Scrolls to where it waits under Shadows")
            Button(made.count == 1 ? "Wake Again" : "Wake All \(made.count)") { freezer.resume(made, in: terminal) }
                .disabled(settling || made.contains { freezer.opening.contains($0.id) })
                .help("Changed your mind? Opens " + (made.count == 1 ? "it" : "each one") + " again"
                      + (made.allSatisfy { $0.kind == .session || $0.kind == .command } ? " in a new \(terminal.rawValue) tab." : "."))
            Button { freezer.outcome = nil } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Dismiss").help("Dismiss")
        }
        .padding(.horizontal, 12).frame(minHeight: 60)
        .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.tint.opacity(0.28)))
    }
}
