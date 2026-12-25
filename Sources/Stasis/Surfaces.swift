import AppKit
import ProcessKit
import SwiftUI

/// A place outside the main window where Stasis shows up. The menu bar is always there. The rest are the user's choice.
enum Surface: String, CaseIterable, Identifiable {
    case menuBar, launcher, island, shelf, dock, stack
    var id: Self { self }

    /// Where the choice is kept. The shelf's is the one it has always had.
    var key: String {
        switch self {
        case .menuBar: "surfaceMenuBar"
        case .launcher: "surfaceLauncher"
        case .island: "surfaceIsland"
        case .shelf: "shelfShown"
        case .dock: "surfaceDock"
        case .stack: "surfaceStack"
        }
    }

    /// On until the user says otherwise. The notch is asked for, because other apps use it too,
    /// and so is the stack, because it changes what a click on the Dock icon does.
    var standard: Bool { self != .island && self != .stack }

    var title: String {
        switch self {
        case .menuBar: "Menu bar"
        case .launcher: "Launcher"
        case .island: "Notch island"
        case .shelf: "Floating shelf"
        case .dock: "Stasis in the Dock"
        case .stack: "Dock stack"
        }
    }

    var chip: String? {
        switch self {
        case .menuBar: "always on"
        case .island: "notch Macs"
        case .stack: "like Downloads"
        default: nil
        }
    }

    var detail: String {
        switch self {
        case .menuBar: "Memory at a glance. Click for what is resting, each with Wake."
        case .launcher: "Press the shortcut in any app, then type a name to wake what rests, rest what is quiet, or ask Scout."
        case .island: "Point at the notch for what is resting. It widens by itself only when memory gets tight. Leave it off if another app uses the notch."
        case .shelf: "Tiles for what is open, quiet and resting, floating above every window."
        case .dock: "Right-click the Dock icon to wake what rests or rest what is quiet. Off, the icon is there only while the Stasis window is open."
        case .stack: "Click the Dock icon and what is resting fans out above it. Click one to wake it. A browser's windows open sideways, each drawn as the window it was. Open Stasis is at the top of the fan."
        }
    }
}

/// Owns every surface, turns each on and off, and does what they all offer: wake, rest and go to.
@MainActor @Observable
final class Surfaces {
    let model: MonitorModel
    /// Opens the main window. Set once the window has been drawn.
    @ObservationIgnored var showMonitor: (() -> Void)?
    private(set) var on = Set<Surface>()
    /// The launcher's shortcut is held by something else.
    private(set) var shortcutTaken = false
    var shortcut: Shortcut {
        didSet {
            guard shortcut != oldValue else { return }
            UserDefaults.standard.set(shortcut.rawValue, forKey: "launcherShortcut")
            apply(.launcher)
        }
    }

    @ObservationIgnored private let shelf = ShelfController()
    @ObservationIgnored private let launcher = LauncherController()
    @ObservationIgnored private let island = IslandController()
    @ObservationIgnored private let stack = StackController()
    @ObservationIgnored private var settings: NSWindow?
    /// The problem a card is showing, so it is not shown twice.
    @ObservationIgnored private var told: String?

    init(model: MonitorModel) {
        self.model = model
        shortcut = UserDefaults.standard.string(forKey: "launcherShortcut").flatMap(Shortcut.init) ?? .option
    }

    func start() {
        let defaults = UserDefaults.standard
        on = Set(Surface.allCases.filter { $0 == .menuBar || defaults.object(forKey: $0.key) as? Bool ?? $0.standard })
        Surface.allCases.forEach(apply)
        watchProblems()
    }

    func set(_ surface: Surface, _ value: Bool) {
        guard surface != .menuBar, on.contains(surface) != value else { return }
        if value { on.insert(surface) } else { on.remove(surface) }
        UserDefaults.standard.set(value, forKey: surface.key)
        apply(surface)
    }

    private func apply(_ surface: Surface) {
        let wanted = on.contains(surface)
        switch surface {
        case .menuBar:
            break
        case .launcher:
            if !wanted { launcher.hide(model) }
            shortcutTaken = !launcher.listen(wanted ? shortcut : nil) { [weak self] in self?.toggleLauncher() }
        case .island:
            if wanted { island.show(self) } else { island.hide() }
        case .shelf:
            if wanted {
                shelf.show(model: model, openHome: { [weak self] in self?.openStasis($0) }, hide: { [weak self] in self?.set(.shelf, false) })
            } else {
                shelf.hide(model: model)
            }
        case .dock:
            applyDock()
            if !wanted { stack.hide() }
        case .stack:
            if !wanted { stack.hide() }
        }
    }

    // MARK: The Dock

    /// In the Dock when the user wants it there, and while the main window is open so its menus can be reached.
    private func applyDock() {
        let policy: NSApplication.ActivationPolicy = on.contains(.dock) || model.mainVisible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let front = NSApp.isActive
        NSApp.setActivationPolicy(policy)
        // Changing it can send the app's windows behind the others.
        if front { DispatchQueue.main.async { NSApp.activate() } }
    }

    /// The main window opened or closed.
    func mainWindowChanged() { applyDock() }

    /// A click on the Dock icon while Stasis is running. True when the stack took it, so the window is not opened for it.
    /// With nothing resting, or when Stasis was asked for some other way, the click does what it always did.
    func dockClicked() -> Bool {
        guard on.contains(.stack), on.contains(.dock) else { return false }
        return stack.toggle(self)
    }

    /// What a right-click on the Dock icon offers: what rests, to wake, and what is quiet, to rest.
    func dockMenu() -> NSMenu {
        let quietMinutes = UserDefaults.standard.object(forKey: "homeQuietMinutes") as? Int ?? 60
        let reach = Reach(model, quietMinutes: quietMinutes)
        let menu = NSMenu()
        func head(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if !reach.resting.isEmpty {
            head("Resting · \(memoryLabel(reach.restingBytes)) kept free")
            for item in reach.resting.prefix(8) {
                menu.addItem(ActionItem("Wake \(item.name) · \(memoryLabel(item.bytes))") { [weak self] in self?.wake(item) })
            }
            if reach.resting.count > 8 { menu.addItem(ActionItem("\(reach.resting.count - 8) More in Shadows") { [weak self] in self?.openStasis(.freezer) }) }
            menu.addItem(.separator())
        }
        if !reach.quiet.isEmpty {
            head("Quiet · \(memoryLabel(reach.quietBytes)) could rest")
            for item in reach.quiet.prefix(6) {
                menu.addItem(ActionItem("Rest \(item.name)… · \(memoryLabel(item.bytes))") { [weak self] in self?.rest(item) })
            }
            menu.addItem(.separator())
        }
        if reach.resting.isEmpty && reach.quiet.isEmpty {
            head("Nothing is resting or quiet")
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("Ask Scout…") { [weak self] in self?.ask(nil) })
        menu.addItem(ActionItem("Search Stasis…") { [weak self] in self?.showLauncher() })
        menu.addItem(ActionItem("Where Stasis Shows Up…") { [weak self] in self?.showSettings() })
        return menu
    }

    // MARK: What every surface can do

    func openStasis(_ panel: Panel, project: ProcessKit.Group? = nil) {
        model.show(panel, project: project)
        showMonitor?()
        NSApp.activate()
    }

    /// Wakes a shadow group. Anything else is left as it is.
    func wake(_ item: Reach.Item) {
        guard case .resting(let group) = item.what else { return }
        model.freezer.resume(group.items, in: .chosen)
    }

    /// Shows the receipt for resting something. Nothing stops until it is confirmed there.
    func rest(_ item: Reach.Item) {
        let freezer = model.freezer
        switch item.what {
        case .resting: return
        case .place(let place): place.propose(to: freezer)
        case .app(let entry): freezer.propose(app: entry.app, title: entry.title, terminal: entry.isTerminal)
        case .window(let spot):
            guard spot.able else {
                let browser = spot.entry.title.replacingOccurrences(of: "Google ", with: "")
                freezer.problem = "The \(browser) profile that shows “\(spot.title)” runs an older Stasis Tab Map, which can go to a window but not rest one. "
                    + "Quit and reopen \(browser) once, or reload the extension at chrome://extensions in that profile."
                return
            }
            freezer.propose(windows: [spot.line], others: spot.others)
        }
        if let plan = freezer.takePlan() { shelf.present(plan, model: model) }
    }

    /// Brings something to the front: an app or a browser window as it is, a project in Stasis, a shadow under Shadows.
    func go(_ item: Reach.Item) {
        switch item.what {
        case .resting: openStasis(.freezer)
        case .place(let place):
            model.homeExpanded.insert(place.id)
            openStasis(.home)
        case .app(let entry): entry.running?.activate()
        case .window(let spot):
            let pid = spot.browser.id.pid
            guard model.tabFeed.front(window: spot.window.chromeID, browser: pid) else {
                model.freezer.problem = "“\(spot.title)” is no longer listed by \(spot.entry.title). It may have closed."
                return
            }
            // The browser comes to the front once the window is the one it will show.
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }
    }

    /// Opens Ask Scout about the Mac, and asks the question if there is one.
    func ask(_ question: String?) {
        model.ask()
        if let question { model.chat.send(question) }
    }

    func toggleShelf() { set(.shelf, !on.contains(.shelf)) }

    func showLauncher() { launcher.show(self) }

    private func toggleLauncher() {
        if launcher.shown { launcher.hide(model) } else { launcher.show(self) }
    }

    func showSettings() {
        if settings == nil {
            let host = NSHostingController(rootView: SurfacesView(surfaces: self))
            host.sizingOptions = []
            let size = host.sizeThatFits(in: CGSize(width: SurfacesView.width, height: 10_000))
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Where Stasis Shows Up"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentViewController = ShelfController.boxed(host)
            window.setContentSize(CGSize(width: SurfacesView.width, height: size.height.rounded(.up)))
            window.center()
            settings = window
        }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    // MARK: Problems

    /// With the shelf hidden and the main window closed, nothing else would say that a wake or a rest went wrong.
    private func watchProblems() {
        withObservationTracking { _ = model.freezer.problem } onChange: { [weak self] in
            Task { @MainActor in
                self?.tell()
                self?.watchProblems()
            }
        }
    }

    private func tell() {
        let freezer = model.freezer
        guard let problem = freezer.problem else { return told = nil }
        guard problem != told, !shelf.shown, !model.mainVisible else { return }
        told = problem
        shelf.float("Stasis could not finish") { close in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                Text(problem).font(.callout).fixedSize(horizontal: false, vertical: true).frame(width: 380, alignment: .leading)
                Button("OK") {
                    freezer.problem = nil
                    close()
                }.keyboardShortcut(.defaultAction)
            }.padding(16)
        }
    }
}

/// The settings for where Stasis shows up: one row for each surface, with a small picture of it.
struct SurfacesView: View {
    static let width: CGFloat = 640
    @Bindable var surfaces: Surfaces

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Where Stasis shows up").font(.system(size: 22, weight: .semibold))
                Text("The menu bar is always there. Everything else is up to you, and each one reaches what is resting.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 14)
            ForEach(Surface.allCases) { surface in
                Divider()
                row(surface)
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .padding(.bottom, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ surface: Surface) -> some View {
        let noNotch = surface == .island && IslandController.notch == nil
        // The stack fans out of the Dock icon, so it needs one.
        let noDock = surface == .stack && !surfaces.on.contains(.dock)
        let fixed = surface == .menuBar || noNotch || noDock
        return HStack(spacing: 16) {
            SurfacePicture(surface: surface)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(surface.title).font(.system(size: 14, weight: .semibold))
                    if let chip = surface.chip {
                        Text(chip).font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 7).frame(height: 18).background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
                Text(noNotch ? "This Mac's screen has no notch, or its lid is closed."
                     : noDock ? "Turn on Stasis in the Dock first. The stack fans out of its icon." : surface.detail)
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if surface == .launcher { shortcut }
            }
            Spacer(minLength: 8)
            Toggle(surface.title, isOn: Binding(get: { surfaces.on.contains(surface) && !noNotch && !noDock }, set: { surfaces.set(surface, $0) }))
                .toggleStyle(.switch).labelsHidden().disabled(fixed)
                .help(surface == .menuBar ? "The menu bar is how Stasis is always reached, so it stays on" : "")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    /// The launcher's key, and a line when something else has it.
    private var shortcut: some View {
        HStack(spacing: 8) {
            Picker("Shortcut", selection: $surfaces.shortcut) {
                ForEach(Shortcut.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize().controlSize(.small).disabled(!surfaces.on.contains(.launcher))
            if surfaces.shortcutTaken, surfaces.on.contains(.launcher) {
                Label("Something else has \(surfaces.shortcut.rawValue). Pick another.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }.padding(.top, 2)
    }
}

/// A surface drawn small, on a piece of desktop.
private struct SurfacePicture: View {
    let surface: Surface

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.85, green: 0.81, blue: 0.91), Color(red: 0.74, green: 0.83, blue: 0.84)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch surface {
            case .menuBar:
                VStack(spacing: 4) {
                    Color.white.opacity(0.6).frame(height: 12)
                        .overlay(alignment: .trailing) { Circle().strokeBorder(Color.black.opacity(0.8), lineWidth: 1.2).frame(width: 8, height: 8).padding(.trailing, 12) }
                    RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.85)).frame(width: 52, height: 40)
                        .overlay(alignment: .topLeading) { moons(3).padding(7) }
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 4)
                    Spacer(minLength: 0)
                }
            case .launcher:
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12).opacity(0.88)).frame(width: 84, height: 28)
                    .overlay(alignment: .leading) { Circle().fill(Color.teal).frame(width: 9, height: 9).padding(.leading, 9) }
            case .island:
                VStack(spacing: 0) {
                    ZStack(alignment: .top) {
                        UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12).fill(Color.black.opacity(0.35)).frame(width: 64, height: 22)
                        UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).fill(Color.black).frame(width: 44, height: 14)
                    }
                    Spacer(minLength: 0)
                }
            case .shelf:
                VStack {
                    Spacer(minLength: 0)
                    Capsule().fill(Color.white.opacity(0.78)).frame(width: 84, height: 18)
                        .overlay { tiles([.gray, .gray, .indigo.opacity(0.6), .indigo.opacity(0.6)], size: 9) }
                        .padding(.bottom, 8)
                }
            case .dock:
                VStack(alignment: .leading, spacing: 3) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.9)).frame(width: 40, height: 26)
                        .overlay(alignment: .topLeading) { moons(2).padding(6) }
                        .padding(.leading, 34)
                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.45)).frame(width: 78, height: 20)
                        .overlay { tiles([.gray, .gray, .gray, .teal], size: 12) }
                        .padding(.bottom, 6)
                }
            case .stack:
                // A column of tiles rising from the Dock, with one row opened sideways.
                VStack(alignment: .leading, spacing: 3) {
                    Spacer(minLength: 0)
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 3) {
                            HStack(spacing: 3) {
                                Capsule().fill(Color(white: 0.15).opacity(0.75)).frame(width: 22 - CGFloat(row) * 3, height: 6)
                                RoundedRectangle(cornerRadius: 3).fill(row == 2 ? Color.teal : Color.gray).frame(width: 11, height: 11)
                            }
                            .frame(width: 38, alignment: .trailing)
                            if row == 2 {
                                ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.9)).frame(width: 13, height: 11) }
                            }
                        }
                        .frame(width: 96, alignment: .leading).offset(x: 14 + CGFloat(2 - row) * 2)
                    }
                    RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.45)).frame(width: 78, height: 12).padding(.leading, 21).padding(.bottom, 5)
                }
            }
        }
        .frame(width: 120, height: 66)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }

    /// A few lines of a list, each with the mark of something resting.
    private func moons(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 3) {
                    Circle().fill(Color.indigo.opacity(0.7)).frame(width: 5, height: 5)
                    Capsule().fill(Color.black.opacity(0.22)).frame(width: 22, height: 3)
                }
            }
        }
    }

    private func tiles(_ colors: [Color], size: CGFloat) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: size, height: size)
            }
        }
    }
}
