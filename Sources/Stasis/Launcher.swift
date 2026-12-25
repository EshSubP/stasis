import AppKit
import Carbon.HIToolbox
import ProcessKit
import SwiftUI

/// The keys that open the launcher from anywhere.
enum Shortcut: String, CaseIterable, Identifiable {
    case option = "⌥ Space", controlOption = "⌃ ⌥ Space", shiftOption = "⇧ ⌥ Space"
    var id: Self { self }

    fileprivate var modifiers: Int {
        switch self {
        case .option: optionKey
        case .controlOption: controlKey | optionKey
        case .shiftOption: shiftKey | optionKey
        }
    }
}

/// One key that works in every app. Carbon's hot keys need no permission from the user.
@MainActor private enum HotKey {
    private static var action: (() -> Void)?
    private static var key: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    /// Takes the shortcut, or lets go of it when nil. False when macOS would not give it.
    static func take(_ shortcut: Shortcut?, action: @escaping () -> Void) -> Bool {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        guard let shortcut else { return true }
        self.action = action
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                // Carbon delivers the press on the main thread.
                MainActor.assumeIsolated { HotKey.action?() }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        // "STAS"
        let name = EventHotKeyID(signature: 0x5354_4153, id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(shortcut.modifiers), name, GetApplicationEventTarget(), 0, &key)
        return status == noErr && key != nil
    }
}

/// A search field that opens over whatever is in front: type a name to wake what rests, rest what is quiet, or go to what is open.
@MainActor
final class LauncherController {
    private static let size = CGSize(width: 720, height: 580)
    private var panel: NSPanel?
    private var observer: NSObjectProtocol?

    var shown: Bool { panel != nil }

    /// Listens for the shortcut, or stops when nil. False when the shortcut could not be taken.
    func listen(_ shortcut: Shortcut?, action: @escaping () -> Void) -> Bool {
        HotKey.take(shortcut, action: action)
    }

    func show(_ surfaces: Surfaces) {
        guard panel == nil else { return }
        let model = surfaces.model
        let view = LauncherView(model: model, surfaces: surfaces) { [weak self] in self?.hide(model) }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        // The window keeps one size. The card inside is as tall as its list, and the rest is clear.
        let panel = ShelfController.Floating(contentRect: CGRect(origin: .zero, size: Self.size),
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = ShelfController.boxed(host)
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        // Over a full-screen app too, on whichever desktop is showing.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.setAccessibilityLabel("Stasis launcher")
        let area = ShelfController.pointerScreen?.visibleFrame ?? .zero
        let origin = CGPoint(x: (area.midX - Self.size.width / 2).rounded(), y: (area.maxY - area.height * 0.16 - Self.size.height).rounded())
        panel.setFrame(CGRect(origin: origin, size: Self.size), display: false)
        self.panel = panel
        // Clicking anywhere else puts it away.
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide(model) }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.setCompanionVisible(true, as: "launcher")
        model.setWatching("launcher", true)
    }

    func hide(_ model: MonitorModel) {
        guard let panel else { return }
        self.panel = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        panel.close()
        model.setCompanionVisible(false, as: "launcher")
        model.setWatching("launcher", false)
    }
}

struct LauncherView: View {
    let model: MonitorModel
    let surfaces: Surfaces
    let close: () -> Void

    @AppStorage("homeQuietMinutes") private var quietMinutes = 60
    @State private var query = ""
    @State private var picked = 0
    @FocusState private var typing: Bool

    /// One line of the list, and what Return does on it.
    private struct Row: Identifiable {
        let id: String
        let section: String
        var item: Reach.Item?
        var symbol = "circle"
        let title: String
        let detail: String
        var bytes: UInt64?
        let verb: String
        let run: () -> Void
        /// What ⌘Return does, where there is a second thing to do.
        var other: (verb: String, run: () -> Void)?
    }

    private static let rowHeight: CGFloat = 46, headHeight: CGFloat = 26

    private var words: [Substring] { query.lowercased().split(separator: " ") }

    private func rows() -> [Row] {
        let words = words
        func matches(_ text: String) -> Bool {
            let text = text.lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        let reach = Reach(model, quietMinutes: quietMinutes)
        var rows = [Row]()
        for item in reach.resting where matches("\(item.name) \(item.detail) resting wake") {
            rows.append(Row(id: item.id, section: "Resting", item: item, title: item.name, detail: item.detail, bytes: item.bytes,
                            verb: "Wake", run: { surfaces.wake(item) }, other: ("Show in Stasis", { surfaces.go(item) })))
        }
        for item in reach.quiet.prefix(words.isEmpty ? 6 : 12) where matches("\(item.name) \(item.detail) quiet rest") {
            rows.append(Row(id: item.id, section: "Quiet", item: item, title: item.name, detail: item.detail, bytes: item.bytes,
                            verb: "Rest…", run: { surfaces.rest(item) }, other: ("Go to", { surfaces.go(item) })))
        }
        // What is open is found by name. Listing all of it unasked would bury what rests.
        if !words.isEmpty {
            for item in reach.open.filter({ matches("\($0.name) \($0.detail)") }).prefix(10) {
                rows.append(Row(id: item.id, section: "Open", item: item, title: item.name, detail: item.detail, bytes: item.bytes,
                                verb: "Go to", run: { surfaces.go(item) }, other: ("Rest…", { surfaces.rest(item) })))
            }
        }
        let shelf = surfaces.on.contains(.shelf)
        let commands = [
            Row(id: "open", section: "Stasis", symbol: "house", title: "Open Stasis", detail: "Home, with everything running",
                verb: "Open", run: { surfaces.openStasis(.home) }),
            Row(id: "shadows", section: "Stasis", symbol: "moon.zzz", title: "Shadows", detail: "Everything that is resting, with its notes",
                verb: "Open", run: { surfaces.openStasis(.freezer) }),
            Row(id: "shelf", section: "Stasis", symbol: "dock.rectangle", title: shelf ? "Hide Shelf" : "Show Shelf",
                detail: "The floating strip of what is open, quiet and resting", verb: shelf ? "Hide" : "Show",
                run: { surfaces.set(.shelf, !shelf) }),
            Row(id: "surfaces", section: "Stasis", symbol: "square.grid.2x2", title: "Where Stasis Shows Up…",
                detail: "Menu bar, launcher, notch, shelf and Dock", verb: "Open", run: { surfaces.showSettings() }),
        ]
        rows += commands.filter { matches("\($0.title) \($0.detail)") }
        let question = query.trimmingCharacters(in: .whitespaces)
        if question.isEmpty {
            rows.append(Row(id: "ask", section: "Stasis", symbol: "sparkles", title: "Ask Scout", detail: "Anything about this Mac",
                            verb: "Ask", run: { surfaces.ask(nil) }))
        } else {
            rows.append(Row(id: "ask", section: "Scout", symbol: "sparkles", title: "Ask Scout", detail: "“\(question)”",
                            verb: "Ask", run: { surfaces.ask(question) }))
        }
        return rows
    }

    private func perform(_ run: () -> Void) {
        close()
        run()
    }

    var body: some View {
        let rows = rows()
        let chosen = min(picked, rows.count - 1)
        let heads = Set(rows.map(\.section)).count
        let height = CGFloat(rows.count) * Self.rowHeight + CGFloat(heads) * Self.headHeight + 12
        ZStack(alignment: .top) {
            // A click beside the card puts the launcher away, as a click in another app does.
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
            VStack(spacing: 0) {
                field(rows, chosen)
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index == 0 || rows[index - 1].section != row.section { head(row.section, reach: rows) }
                                line(row, index: index, chosen: index == chosen).id(row.id)
                            }
                        }.padding(.horizontal, 8).padding(.vertical, 6)
                    }
                    .frame(height: min(height, 400))
                    .onChange(of: picked) { _, _ in
                        if rows.indices.contains(chosen) { scroll.scrollTo(rows[chosen].id) }
                    }
                }
                Divider()
                footer(rows.indices.contains(chosen) ? rows[chosen] : nil)
            }
            .frame(width: 640)
            .background {
                // The shadow is cast by a plain shape behind the glass, which casts none of its own.
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.4))
                    .shadow(color: .black.opacity(0.35), radius: 26, y: 12)
                Glass(material: .hudWindow).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.16)))
            .padding(.top, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { typing = true }
        .onChange(of: query) { _, _ in picked = 0 }
        .onExitCommand(perform: close)
        .background {
            Button("Other Action") {
                if rows.indices.contains(chosen), let other = rows[chosen].other { perform(other.run) }
            }
            .keyboardShortcut(.return, modifiers: .command).hidden()
        }
    }

    private func field(_ rows: [Row], _ chosen: Int) -> some View {
        let moving = !model.freezer.stopping.isEmpty || !model.freezer.opening.isEmpty || model.freezer.reading > 0
        return HStack(spacing: 12) {
            ScoutFigure(mood: moving ? .busy : .calm, size: 34, lively: moving)
            TextField("Search", text: $query, prompt: Text("Wake, rest or find something, or ask Scout"))
                .textFieldStyle(.plain).font(.system(size: 20)).focused($typing)
                .onSubmit { if rows.indices.contains(chosen) { perform(rows[chosen].run) } }
                .onKeyPress(.downArrow) {
                    picked = min(chosen + 1, rows.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    picked = max(chosen - 1, 0)
                    return .handled
                }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
                .accessibilityLabel("Search Stasis")
            Text(surfaces.shortcut.rawValue).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 7).frame(height: 22).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.leading, 16).padding(.trailing, 14).frame(height: 60)
    }

    private func head(_ section: String, reach rows: [Row]) -> some View {
        let bytes = rows.filter { $0.section == section }.compactMap(\.bytes).reduce(0, +)
        let note = section == "Resting" ? "kept free" : section == "Quiet" ? "could rest" : ""
        return HStack(spacing: 5) {
            Text(section).fontWeight(.semibold)
            if bytes > 0, !note.isEmpty { Text("\(memoryLabel(bytes)) \(note)").monospacedDigit() }
            Spacer()
        }
        .font(.system(size: 10)).foregroundStyle(.secondary).textCase(.uppercase)
        .padding(.horizontal, 10).frame(height: Self.headHeight, alignment: .bottom).padding(.bottom, 0)
    }

    private func line(_ row: Row, index: Int, chosen: Bool) -> some View {
        Button { perform(row.run) } label: {
            HStack(spacing: 11) {
                SwiftUI.Group {
                    if let item = row.item {
                        ReachIcon(item: item, feed: model.tabFeed)
                    } else {
                        Image(systemName: row.symbol).font(.system(size: 14)).foregroundStyle(.secondary)
                            .frame(width: 28, height: 28).background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).fontWeight(.medium)
                    Text(row.detail).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength: 8)
                if let bytes = row.bytes, bytes > 0 {
                    Text(memoryLabel(bytes)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                if chosen {
                    Text("\(row.verb)  ↩").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 22).background(Color.accentColor, in: Capsule())
                }
            }
            .padding(.horizontal, 10).frame(height: Self.rowHeight)
            .background(Color.primary.opacity(chosen ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { picked = index } }
        .accessibilityLabel("\(row.title), \(row.detail)").accessibilityHint(row.verb)
    }

    private func footer(_ row: Row?) -> some View {
        HStack(spacing: 14) {
            if let snapshot = model.snapshot {
                HStack(spacing: 6) {
                    Circle().fill(snapshot.pressure.tint).frame(width: 7, height: 7)
                    Text("Memory pressure \(snapshot.pressure.title.lowercased())" + (snapshot.usedPercent.map { " · \($0)% used" } ?? ""))
                }
            }
            Spacer()
            if let other = row?.other { Text("⌘↩  \(other.verb)") }
            Text("esc  Close")
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
        .padding(.horizontal, 16).frame(height: 32)
    }
}
