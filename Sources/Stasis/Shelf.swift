import AppKit
import ChromeKit
import ProcessKit
import SwiftUI

/// A strip that floats over every window and Space: what is open, what has gone quiet, and the shadows of what has rested.
/// It is where rested work lives, so it stays in sight without opening Stasis, and each tile opens what is inside it.
@MainActor
final class ShelfController {
    /// Floats without taking the keyboard from the app in front. It can become key so its popovers work.
    final class Floating: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    /// Wraps a SwiftUI view's controller so that its view sits inside a plain one, and is never a window's own content view.
    /// As the content view, SwiftUI resizes the window after every layout to the size its content asks for. A size no
    /// window can take, half a point say, is asked for again each time, and each resize lays the window out again, until
    /// the stack runs out. Inside a plain view SwiftUI leaves the window's size alone.
    static func boxed(_ host: NSViewController) -> NSViewController {
        let box = NSView()
        host.view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: box.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: box.topAnchor), host.view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        let outer = NSViewController()
        outer.view = box
        outer.addChild(host)
        return outer
    }

    private var panel: NSPanel?
    /// The receipt for a rest that was started from the shelf.
    private var receipt: NSPanel?
    private var observers = [NSObjectProtocol]()
    /// The middle of its bottom edge. It grows and shrinks around this point.
    private var anchor = CGPoint.zero
    private var placing = false

    var shown: Bool { panel != nil }

    /// `hide` is what Hide Shelf in its menu does, so whoever keeps the choice hears of it.
    func show(model: MonitorModel, openHome: @escaping (Panel) -> Void, hide: @escaping () -> Void) {
        guard panel == nil else { return }
        let view = ShelfView(model: model, open: openHome, hide: hide,
                             rest: { [weak self] plan in self?.present(plan, model: model) },
                             setUp: { [weak self] profile, app, name, browser in
                                 self?.guide(profile, app: app, name: name, browser: browser, model: model)
                             })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let panel = Floating(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = Self.boxed(host)
        panel.isFloatingPanel = true
        panel.level = .floating
        // On every desktop, but not over an app that has taken the whole screen.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.setAccessibilityLabel("Stasis shelf")
        self.panel = panel
        anchor = savedAnchor() ?? defaultAnchor()
        let centre = NotificationCenter.default
        observers = [
            centre.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            },
            // Dragging it anywhere moves the point it sits on.
            centre.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.moved() }
            },
            centre.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.onScreen(self.anchor) { self.anchor = self.defaultAnchor() }
                    self.place()
                }
            },
        ]
        place()
        panel.orderFrontRegardless()
        model.setShelfVisible(true)
    }

    func hide(model: MonitorModel) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.close()
        panel = nil
        receipt?.close()
        receipt = nil
        model.setShelfVisible(false)
    }

    /// Just above the Dock, in the middle of the screen with the menu bar.
    private func defaultAnchor() -> CGPoint {
        let area = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? .zero
        return CGPoint(x: area.midX, y: area.minY + 10)
    }

    private func onScreen(_ point: CGPoint) -> Bool {
        NSScreen.screens.contains { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    private func savedAnchor() -> CGPoint? {
        guard let saved = UserDefaults.standard.array(forKey: "shelfAnchor") as? [Double], saved.count == 2 else { return nil }
        let point = CGPoint(x: saved[0], y: saved[1])
        return onScreen(point) ? point : nil
    }

    private func place() {
        guard let panel else { return }
        placing = true
        panel.setFrameOrigin(CGPoint(x: (anchor.x - panel.frame.width / 2).rounded(), y: anchor.y.rounded()))
        panel.invalidateShadow()
        placing = false
    }

    /// Shows the receipt in a small window of its own above the shelf, so resting from here never needs the main window.
    /// It takes the keyboard for the note, without bringing Stasis in front of the app in use.
    /// The launcher, the notch and the Dock menu show theirs here too, whether or not the shelf is up.
    func present(_ plan: Freezer.Plan, model: MonitorModel) {
        float("Rest \(plan.name)") { close in
            RestReceipt(plan: plan, freezer: model.freezer, used: model.snapshot?.used, updated: model.updated, close: close)
        }
    }

    /// Walks through adding the extension to one Chrome profile. It stays up while Chrome is in front.
    private func guide(_ profile: ChromeProfile, app: String, name: String, browser: Int32, model: MonitorModel) {
        float("Add Stasis Tab Map to \(profile.name)") { close in
            ProfileGuide(profile: profile, app: app, appName: name, close: close) {
                Set(model.tabFeed.reports(browser: browser).compactMap(\.profile)).count
            }
        }
    }

    /// Shows a card in a floating window of its own, centred above the shelf. One at a time.
    /// Without the shelf it sits a little above the middle of the screen the pointer is on.
    /// Only this sizes the window. The card says how big it is, and the window follows on the next turn of the run loop.
    func float(_ label: String, @ViewBuilder _ content: (@escaping () -> Void) -> some View) {
        receipt?.close()
        let close: () -> Void = { [weak self] in
            self?.receipt?.close()
            self?.receipt = nil
        }
        let window = Floating(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let view = content(close)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.16)))
            // The card keeps its own size whatever size the window is, so the two cannot push each other.
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self, weak window] size in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let self, let window { self.fit(window, to: size) }
                    }
                }
            }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        window.contentViewController = Self.boxed(host)
        window.isFloatingPanel = true
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setAccessibilityLabel(label)
        let size = Self.whole(host.sizeThatFits(in: CGSize(width: 10_000, height: 10_000)))
        let shelf = panel?.frame
        let area = (panel?.screen ?? Self.pointerScreen)?.visibleFrame ?? shelf ?? .zero
        let x = min(max((shelf?.midX ?? area.midX) - size.width / 2, area.minX + 12), area.maxX - size.width - 12)
        let y = min(shelf.map { $0.maxY + 12 } ?? area.midY - size.height / 2 + area.height * 0.06, area.maxY - size.height - 12)
        // Sized and placed in one step, and drawn when it comes to the front, not here in the middle of a click.
        window.setFrame(CGRect(origin: CGPoint(x: x.rounded(), y: max(y, area.minY + 12).rounded()), size: size), display: false)
        receipt = window
        window.makeKeyAndOrderFront(nil)
    }

    /// The screen the pointer is on, which is where the user is looking.
    static var pointerScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    /// Whole points, so the size asked for is the size the window gets.
    private static func whole(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    /// Makes a floating card's window the size its card has become, as when a line on the receipt is ticked.
    /// Its bottom edge stays where it is, above the shelf, unless the top would leave the screen.
    private func fit(_ window: NSWindow, to card: CGSize) {
        let size = Self.whole(card)
        guard window === receipt, size.width > 0, size.height > 0, size != window.frame.size else { return }
        var frame = window.frame
        frame.origin.x = (frame.midX - size.width / 2).rounded()
        if let area = window.screen?.visibleFrame { frame.origin.y = min(frame.minY, max(area.minY + 12, area.maxY - size.height - 12)) }
        frame.size = size
        window.setFrame(frame, display: true)
    }

    private func moved() {
        guard let panel, !placing else { return }
        anchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY)
        UserDefaults.standard.set([Double(anchor.x), Double(anchor.y)], forKey: "shelfAnchor")
    }
}

/// One open window of a browser, as the shelf shows it.
struct Spot {
    let entry: AppEntry
    let browser: ProcessNode
    let window: TabMemory.Window
    let bytes: UInt64
    /// Whether the extension in its profile can bring the window forward. Every version can.
    let reachable: Bool
    /// Whether that extension is the current one, which rests windows too.
    let able: Bool
    /// How long since any tab in it was looked at, once that is past the quiet time and nothing in it is playing.
    let quiet: TimeInterval?
    /// How many other windows of the browser are open.
    let others: Int

    var id: String { "window \(browser.id.pid) \(window.chromeID)" }
    var title: String { window.front?.name ?? "Window \(window.id)" }
    /// "12 tabs · github.com, docs.google.com +2"
    var summary: String {
        let hosts = window.hosts
        return (window.tabs.count == 1 ? "1 tab" : "\(window.tabs.count) tabs")
            + (hosts.isEmpty ? "" : " · " + hosts.prefix(2).joined(separator: ", ") + (hosts.count > 2 ? " +\(hosts.count - 2)" : ""))
    }
    var line: Freezer.Plan.Window {
        Freezer.Plan.Window(browser: browser.id, app: entry.app.id, appName: entry.title, window: window.chromeID, title: title,
                            tabs: window.tabs.count, hosts: window.hosts, bytes: bytes)
    }

    /// The open windows of a browser in the order they were opened, so a tile keeps its place. Resting ones are left out.
    @MainActor static func all(_ entry: AppEntry, _ browser: ProcessNode, feed: TabFeed, at now: Date, quietAfter limit: TimeInterval) -> [Spot] {
        let memory = TabMemory(browser: browser, reports: feed.reports(browser: browser.id.pid, now: now))
        let open = memory.windows.filter { !memory.resting.contains($0.chromeID) }.sorted { $0.chromeID < $1.chromeID }
        return open.map { window in
            let able = window.tabs.contains { memory.showable.contains($0.id) }
            let idle = window.lastUsed.map { now.timeIntervalSince($0) } ?? 0
            return Spot(entry: entry, browser: browser, window: window, bytes: memory.bytes(in: window),
                        reachable: window.tabs.contains { memory.reachable.contains($0.id) }, able: able,
                        quiet: able && idle >= limit && !window.tabs.contains(where: \.audible) ? idle : nil, others: open.count - 1)
        }
    }
}

/// Something on the shelf that is running: a browser, one of its windows, a project folder, or an app that has gone quiet.
private enum Live: Identifiable {
    case browser(AppEntry, ProcessNode), window(Spot), place(Place), app(AppEntry)

    var id: String {
        switch self {
        case .browser(let entry, _): "browser " + entry.id
        case .window(let spot): spot.id
        case .place(let place): "project " + (place.id.path ?? place.id.name)
        case .app(let entry): "app " + entry.id
        }
    }
}

func ago(_ seconds: TimeInterval) -> String {
    Duration.seconds(max(60, seconds)).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

struct ShelfView: View {
    let model: MonitorModel
    let open: (Panel) -> Void
    let hide: () -> Void
    /// Shows the receipt for a plan beside the shelf.
    let rest: (Freezer.Plan) -> Void
    /// Shows how to add the extension to one profile of a browser: the profile, the browser's bundle, name and process.
    let setUp: (ChromeProfile, String, String, Int32) -> Void

    @AppStorage("homeQuietMinutes") private var quietMinutes = 60
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    /// Folded down to Scout and two counts.
    @AppStorage("shelfCompact") private var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tile whose popover is showing.
    @State private var peek: String?
    /// Shadows that have just landed, by group.
    @State private var fresh = Set<String>()
    /// Why something could not be brought to the front.
    @State private var lost: String?

    /// How many tiles each zone may show, so the strip fits the narrowest screen. The fullest zone gives way first.
    static func share(_ counts: [Int], of capacity: Int) -> [Int] {
        var caps = counts
        while caps.reduce(0, +) > capacity, let most = caps.indices.max(by: { caps[$0] < caps[$1] }), caps[most] > 2 { caps[most] -= 1 }
        return caps
    }

    var body: some View {
        let freezer = model.freezer
        let places = model.snapshot.map { Place.all(in: $0, at: model.updated, quietMinutes: quietMinutes) } ?? []
        let apps = model.openApps
        let limit = Double(quietMinutes) * 60
        // Open: each browser followed by its windows, and projects with an agent session that is not quiet yet.
        // A window nobody has looked at for the quiet time moves along to Quiet.
        var browsers = [Live](), idleWindows = [Spot]()
        for entry in apps {
            guard let node = entry.app.roots.first(where: \.isChrome) else { continue }
            let spots = Spot.all(entry, node, feed: model.tabFeed, at: model.updated, quietAfter: limit)
            browsers.append(.browser(entry, node))
            browsers += spots.filter { $0.quiet == nil }.map { .window($0) }
            idleWindows += spots.filter { $0.quiet != nil }
        }
        let busy: [Live] = places.filter { !$0.isQuiet(after: quietMinutes) && !$0.sessions.isEmpty }
            .sorted { $0.project.bytes > $1.project.bytes }.map { .place($0) }
        // Quiet: projects whose sessions are all idle, and apps nobody has used for as long.
        // A terminal is never offered, because everything running in its tabs would end with it.
        let idleApps = apps.filter { model.idle($0, after: limit) }
        let quietPlaces = places.filter { $0.isQuiet(after: quietMinutes) }.sorted { $0.project.bytes > $1.project.bytes }
        let quietBytes = quietPlaces.flatMap(\.due).reduce(UInt64(0)) { $0 + $1.bytes } + idleApps.reduce(0) { $0 + $1.app.bytes }
            + idleWindows.reduce(0) { $0 + $1.bytes }
        let quiet: [Live] = quietPlaces.map { .place($0) } + idleWindows.map { .window($0) } + idleApps.map { .app($0) }
        let running = browsers + busy
        let folders = places.compactMap(\.id.path)
        let groups = ShadowGroup.all(freezer.frozen, projects: folders)
        let room = NSScreen.screens.map(\.visibleFrame.width).min() ?? 1440
        let caps = Self.share([running.count, quiet.count, groups.count], of: max(8, Int((room - 190) / 62)))
        let moving = !freezer.stopping.isEmpty || !freezer.opening.isEmpty || freezer.reading > 0
        let mood: ScoutMood = moving ? .busy : !fresh.isEmpty ? .pleased : quiet.isEmpty ? .asleep : .calm
        return VStack(spacing: 8) {
            if let text = freezer.problem ?? lost { notice(text, freezer) }
            HStack(alignment: .bottom, spacing: compact ? 10 : 14) {
                Button { open(.home) } label: {
                    ScoutFigure(mood: mood, size: compact ? 30 : 44, lively: moving || !fresh.isEmpty).padding(.bottom, compact ? 0 : 14)
                }
                .buttonStyle(ScoutPress()).help("Open Stasis").accessibilityLabel("Open Stasis")
                if compact {
                    folded(quiet: quiet.count, resting: groups, moving: moving)
                } else {
                    if !running.isEmpty {
                        zone("Open", "") { tiles(running, cap: caps[0], quiet: false, freezer) }
                        rule
                    }
                    if !quiet.isEmpty {
                        zone("Quiet", quietBytes > 0 ? memoryLabel(quietBytes) + " could rest" : "") { tiles(quiet, cap: caps[1], quiet: true, freezer) }
                        rule
                    }
                    zone("Resting", groups.isEmpty ? "" : memoryLabel(groups.reduce(0) { $0 + $1.bytes }) + " kept free") {
                        if groups.isEmpty {
                            slot.help("What you rest waits here until you wake it")
                        } else {
                            ForEach(groups.prefix(groups.count > caps[2] ? caps[2] - 1 : caps[2])) { shadowTile($0, freezer) }
                            if groups.count > caps[2] { more(groups.count - caps[2] + 1) { open(.freezer) } }
                        }
                    }
                    Button { compact = true } label: {
                        Image(systemName: "chevron.compact.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
                            .frame(width: 18, height: 58).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.bottom, 4).help("Fold the shelf down to its counts").accessibilityLabel("Fold shelf")
                }
            }
            .padding(.horizontal, compact ? 12 : 16).padding(.top, compact ? 7 : 9).padding(.bottom, compact ? 7 : 8)
            .fixedSize()
            .background(Glass(material: .hudWindow).clipShape(RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: compact ? 18 : 22, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.4), value: groups.map { "\($0.id) \($0.items.count)" })
        .animation(reduceMotion ? nil : .default, value: quiet.map(\.id) + running.map(\.id))
        .animation(reduceMotion ? nil : .snappy, value: compact)
        .onChange(of: freezer.frozen.map(\.id)) { old, new in
            // What has just come to rest is pointed out for a few seconds, so it is seen to land here.
            let arrived = freezer.frozen.filter { !old.contains($0.id) }.map { $0.home(among: folders) }
            guard !arrived.isEmpty, new.count > 0 else { return }
            fresh.formUnion(arrived)
            Task {
                try? await Task.sleep(for: .seconds(5))
                fresh.subtract(arrived)
            }
        }
        // Chrome reports every two seconds while its windows are listed.
        .onChange(of: peek?.hasPrefix("browser ") == true) { _, listing in model.tabFeed.watchers = listing ? 1 : 0 }
        .onDisappear { model.tabFeed.watchers = 0 }
        .contextMenu {
            Button("Open Stasis") { open(.home) }
            Button("Shadows in Detail") { open(.freezer) }
            Divider()
            Button(compact ? "Unfold Shelf" : "Fold Shelf") { compact.toggle() }
            Button("Hide Shelf", action: hide)
        }
        .environment(freezer)
    }

    private func showing(_ id: String) -> Binding<Bool> {
        Binding(get: { peek == id }, set: { if !$0, peek == id { peek = nil } })
    }

    /// Opens the receipt for whatever was just proposed, beside the shelf.
    private func confirm(_ freezer: Freezer) {
        peek = nil
        if let plan = freezer.takePlan() { rest(plan) }
    }

    // MARK: Pieces of the strip

    private var rule: some View {
        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 58).padding(.bottom, 4)
    }

    private func zone(_ title: String, _ detail: String, @ViewBuilder tiles: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(title).fontWeight(.semibold)
                if !detail.isEmpty { Text(detail).monospacedDigit() }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary).textCase(.uppercase).padding(.leading, 9).fixedSize()
            HStack(alignment: .top, spacing: 2, content: tiles)
        }
    }

    /// Something went wrong, or could not be found. Said here, because the main window may be closed.
    private func notice(_ text: String, _ freezer: Freezer) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).lineLimit(6).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                freezer.problem = nil
                lost = nil
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 9).frame(width: 440)
        .background(Glass(material: .hudWindow).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.5)))
    }

    /// The shelf folded down: how much is resting and how much has gone quiet.
    private func folded(quiet: Int, resting: [ShadowGroup], moving: Bool) -> some View {
        Button { compact = false } label: {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    if moving { ProgressView().controlSize(.mini) } else { Image(systemName: "moon.zzz.fill").foregroundStyle(.tint) }
                    Text(resting.isEmpty ? "Nothing resting" : "\(resting.count) resting").fontWeight(.medium)
                    if !resting.isEmpty { Text(memoryLabel(resting.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary) }
                }
                if quiet > 0 { Text("\(quiet) quiet").foregroundStyle(.secondary) }
                Image(systemName: "chevron.compact.up").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12)).monospacedDigit().frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Unfold the shelf").accessibilityLabel("Unfold shelf")
    }

    @ViewBuilder private func tiles(_ items: [Live], cap: Int, quiet: Bool, _ freezer: Freezer) -> some View {
        ForEach(items.prefix(items.count > cap ? cap - 1 : cap)) { item in
            switch item {
            case .browser(let entry, let node): browserTile(entry, node, freezer)
            case .window(let spot): windowTile(spot, freezer)
            case .place(let place): placeTile(place, quiet: quiet, freezer)
            case .app(let entry): appTile(entry, freezer)
            }
        }
        if items.count > cap { more(items.count - cap + 1) { open(.home) } }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .bold)).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16).background(color, in: Capsule()).offset(x: 6, y: -6)
    }

    private var moon: some View {
        Image(systemName: "moon.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
            .frame(width: 15, height: 15).background(Color.indigo, in: Circle()).offset(x: 5, y: -5)
    }

    // MARK: Tiles

    /// A project folder. Its popover lists the sessions and commands in it, each one click from its terminal tab.
    private func placeTile(_ place: Place, quiet: Bool, _ freezer: Freezer) -> some View {
        let id = Live.place(place).id
        let state = place.working ? "an agent is working" : place.quiet.map { "quiet for " + ago($0) } ?? "open"
        return ShelfTile(caption: place.id.name) { peek = peek == id ? nil : id } icon: {
            Text(place.id.name.prefix(1).uppercased()).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                .frame(width: 38, height: 38).background(placeColor(place.id).gradient, in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if quiet { moon } else if place.working {
                        Circle().fill(.green).frame(width: 10, height: 10).overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .help("\(place.id.name): \(place.summary), \(state). Click to see what is in it.")
        .accessibilityLabel("\(place.id.name), \(state), \(memoryLabel(place.project.bytes))")
        .popover(isPresented: showing(id), arrowEdge: .top) {
            PlacePeek(place: place, updated: model.updated, canRest: !freezer.unreadable) { pid, name in
                peek = nil
                Task {
                    if let problem = await Jump.go(to: pid, titles: [name], terminal: terminal) { lost = "\(name): \(problem)" }
                }
            } rest: {
                place.propose(to: freezer)
                confirm(freezer)
            } openHome: {
                peek = nil
                model.homeExpanded.insert(place.id)
                open(.home)
            }
        }
    }

    /// A browser. Its popover lists its windows, to go to one or rest it.
    private func browserTile(_ entry: AppEntry, _ node: ProcessNode, _ freezer: Freezer) -> some View {
        let id = Live.browser(entry, node).id
        // Windows that are resting have tiles of their own.
        let reports = model.tabFeed.reports(browser: node.id.pid, now: model.updated)
        let windows = Set(reports.flatMap(\.tabs).map(\.window)).subtracting(reports.flatMap { $0.resting ?? [] }.map(\.window)).count
        // "Google Chrome" does not fit under a tile.
        return ShelfTile(caption: entry.title.replacingOccurrences(of: "Google ", with: "")) { peek = peek == id ? nil : id } icon: {
            Image(nsImage: entry.running?.icon ?? AppIcons.icon(entry.id)).resizable().interpolation(.high).frame(width: 38, height: 38)
                .overlay(alignment: .topTrailing) { if windows > 1 { badge("\(windows)", .gray) } }
        }
        .help(windows > 0 ? "\(entry.title): \(windows == 1 ? "1 window" : "\(windows) windows"), \(memoryLabel(entry.app.bytes)). Each has a tile beside this one. Click for the whole list, with what each holds."
              : "\(entry.title), \(memoryLabel(entry.app.bytes)). Click to list its windows.")
        .accessibilityLabel("\(entry.title), \(windows) windows, \(memoryLabel(entry.app.bytes))")
        .popover(isPresented: showing(id), arrowEdge: .top) {
            BrowserPeek(entry: entry, browser: node, feed: model.tabFeed, updated: model.updated, quietMinutes: quietMinutes,
                        canRest: !freezer.unreadable) { windows, picked, others in
                freezer.propose(windows: windows, picked: picked, others: others)
                confirm(freezer)
            } openTabs: {
                peek = nil
                open(.chrome)
            } setUp: { profile in
                peek = nil
                setUp(profile, entry.app.id, entry.title, node.id.pid)
            }
        }
    }

    /// One window of a browser, by the page showing in it. A click brings it forward, as a click in the Dock would.
    /// A quiet one offers to rest first. A right-click lists its tabs.
    private func windowTile(_ spot: Spot, _ freezer: Freezer) -> some View {
        let feed = model.tabFeed
        let name = spot.entry.title.replacingOccurrences(of: "Google ", with: "")
        let older = "The \(name) profile that shows “\(spot.title)” runs an older Stasis Tab Map, which can go to a window but not rest one. "
            + "Quit and reopen \(name) once, or reload the extension at chrome://extensions in that profile. After that it keeps itself up to date."
        let propose = {
            guard spot.able else { return lost = older }
            freezer.propose(windows: [spot.line], others: spot.others)
            confirm(freezer)
        }
        return ShelfTile(caption: spot.title, dim: !spot.reachable) {
            if spot.quiet != nil { peek = peek == spot.id ? nil : spot.id } else { go(spot) }
        } icon: {
            WindowIcon(page: feed.icon(spot.window.front?.icon), app: spot.entry.running?.icon ?? AppIcons.icon(spot.entry.id))
                .opacity(spot.reachable ? 1 : 0.55)
                .overlay(alignment: .topTrailing) {
                    if spot.quiet != nil { moon } else if spot.window.tabs.count > 1 { badge("\(spot.window.tabs.count)", .gray) }
                }
        }
        .help("\(spot.title): \(name) window, \(spot.summary)"
              + (spot.quiet.map { ", not looked at for \(ago($0)). Click to go to it or rest it." } ?? ". Click to go to it.")
              + " Right-click for its tabs.")
        .accessibilityLabel("\(name) window, \(spot.title), \(spot.summary)")
        .contextMenu {
            Button("Go to Window") { go(spot) }
            Button("Rest This Window…", action: propose).disabled(freezer.unreadable)
            Divider()
            // Its tabs in the order of the tab strip, each one click away.
            ForEach(spot.window.tabs.sorted { $0.index < $1.index }.prefix(18), id: \.id) { tab in
                Button { go(spot, tab: tab.id) } label: {
                    Label {
                        Text(String(tab.name.prefix(64)) + (tab.name.count > 64 ? "…" : ""))
                    } icon: {
                        if let picture = feed.icon(tab.icon).flatMap(NSImage.init(data:)) {
                            Image(nsImage: menuSized(picture))
                        } else {
                            Image(systemName: tab.discarded ? "moon" : "globe")
                        }
                    }
                }
            }
            if spot.window.tabs.count > 18 { Text("and \(spot.window.tabs.count - 18) more tabs") }
        }
        .popover(isPresented: showing(spot.id), arrowEdge: .top) {
            WindowPeek(spot: spot, picture: feed.icon(spot.window.front?.icon), canRest: !freezer.unreadable) {
                peek = nil
                go(spot)
            } rest: { propose() }
        }
    }

    private func menuSized(_ picture: NSImage) -> NSImage {
        picture.size = NSSize(width: 16, height: 16)
        return picture
    }

    /// Brings a browser window forward as it is, or one tab of it. The browser comes to the front a moment later,
    /// once the window is the one it will show.
    private func go(_ spot: Spot, tab: Int? = nil) {
        let pid = spot.browser.id.pid
        let asked = tab.map { model.tabFeed.show(tab: $0, browser: pid) } ?? model.tabFeed.front(window: spot.window.chromeID, browser: pid)
        guard asked else {
            lost = "“\(spot.title)” is no longer listed by \(spot.entry.title). It may have closed."
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    /// An app nobody has used for a while.
    private func appTile(_ entry: AppEntry, _ freezer: Freezer) -> some View {
        let id = Live.app(entry).id
        let unused = model.reclaimer.unused(entry.running?.processIdentifier, at: model.updated)
        return ShelfTile(caption: entry.title) { peek = peek == id ? nil : id } icon: {
            Image(nsImage: entry.running?.icon ?? AppIcons.icon(entry.id)).resizable().interpolation(.high).frame(width: 38, height: 38)
                .overlay(alignment: .topTrailing) { moon }
        }
        .help("\(entry.title) has not been used for \(ago(unused)). Resting it frees up to \(memoryLabel(entry.app.bytes)).")
        .accessibilityLabel("\(entry.title), not used for \(ago(unused)), \(memoryLabel(entry.app.bytes))")
        .popover(isPresented: showing(id), arrowEdge: .top) {
            AppPeek(entry: entry, unused: unused, canRest: !freezer.unreadable) {
                peek = nil
                entry.running?.activate()
            } rest: {
                freezer.propose(app: entry.app, title: entry.title, terminal: entry.isTerminal)
                confirm(freezer)
            }
        }
    }

    /// The outline of something that is resting. Clicking it shows what waits there, with Wake.
    private func shadowTile(_ group: ShadowGroup, _ freezer: Freezer) -> some View {
        let isFresh = fresh.contains(group.id)
        let settling = group.items.contains { freezer.stopping[$0.id] != nil }
        let waking = group.items.contains { freezer.opening.contains($0.id) }
        let note = group.items.first { !$0.note.isEmpty }?.note
        let what: String = switch group.kind {
        case .app: "resting"
        case .window: group.items[0].summary ?? "a window"
        case .session, .command: group.items.count == 1 ? group.items[0].title : "\(group.items.count) resting"
        }
        return ShelfTile(caption: group.name, dim: true) { peek = peek == group.id ? nil : group.id } icon: {
            ShadowIcon(group: group, size: 38, lit: isFresh)
                .overlay(alignment: .topTrailing) {
                    if settling || waking {
                        ProgressView().controlSize(.mini).offset(x: 5, y: -5)
                    } else if group.kind == .window, let pages = group.items[0].pages {
                        badge("\(pages.count)", .gray)
                    } else if group.items.count > 1 {
                        badge("\(group.items.count)", group.color)
                    }
                }
                .scaleEffect(isFresh ? 1.12 : 1)
        }
        .transition(.scale(scale: 0.2).combined(with: .opacity))
        .help("\(group.name): \(what), \(memoryLabel(group.bytes)) kept free." + (note.map { " “\($0)”" } ?? "") + " Click to wake.")
        .accessibilityLabel("\(group.name), \(what), \(memoryLabel(group.bytes)) kept free")
        .popover(isPresented: showing(group.id), arrowEdge: .top) {
            ShadowCard(group: group, updated: model.updated, open: .constant([group.id]), showAll: {
                peek = nil
                open(.freezer)
            }, compact: true)
            .frame(width: 480).padding(12).environment(freezer)
        }
    }

    /// The empty place where the first shadow will sit.
    private var slot: some View {
        VStack(spacing: 4) {
            Image(systemName: "moon.zzz").foregroundStyle(.tertiary).frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
            Text("Nothing yet").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary).frame(width: 58)
        }.frame(width: 60)
    }

    private func more(_ count: Int, action: @escaping () -> Void) -> some View {
        ShelfTile(caption: "more", dim: true, action: action) {
            Text("+\(count)").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 38, height: 38).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }.help("Shows the rest in Stasis")
    }
}

/// A browser window drawn small: the icon of the page showing in it, with its browser's icon at the corner.
struct WindowIcon: View {
    let page: Data?
    let app: NSImage
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(Color.primary.opacity(0.09))
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(Color.primary.opacity(0.18))
            if let picture = page.flatMap(NSImage.init(data:)) {
                Image(nsImage: picture).resizable().interpolation(.high).frame(width: size * 0.58, height: size * 0.58)
            } else {
                Image(systemName: "macwindow").font(.system(size: size * 0.42)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            Image(nsImage: app).resizable().interpolation(.high).frame(width: size * 0.42, height: size * 0.42).offset(x: size * 0.13, y: size * 0.1)
        }
    }
}

/// One tile on the shelf: an icon over a short name. It lifts a little under the pointer.
private struct ShelfTile<Icon: View>: View {
    let caption: String
    var dim = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon().offset(y: hovering && !reduceMotion ? -2 : 0)
                Text(caption).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.tail).frame(width: 58)
                    .foregroundStyle(dim ? .secondary : .primary)
            }
            .frame(width: 60).padding(.top, 3)
            .background(Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: What a tile opens

/// A line in a popover that goes somewhere when clicked.
private struct PeekLine<Trailing: View>: View {
    var symbol = "macwindow"
    var picture: NSImage?
    let title: String
    let detail: String
    let bytes: UInt64?
    var help = ""
    let action: (() -> Void)?
    @ViewBuilder let trailing: () -> Trailing

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button { action?() } label: {
                HStack(spacing: 9) {
                    Group {
                        if let picture {
                            Image(nsImage: picture).resizable().interpolation(.high).frame(width: 16, height: 16)
                        } else {
                            Image(systemName: symbol).foregroundStyle(.secondary)
                        }
                    }.frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).fontWeight(.medium)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 6)
                    if action != nil, hovering {
                        Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    if let bytes {
                        Text(bytes > 0 ? memoryLabel(bytes) : "—").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(action == nil)
            trailing()
        }
        .padding(.horizontal, 10).frame(minHeight: 40)
        .background(Color.primary.opacity(hovering && action != nil ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct PeekHeader<Icon: View>: View {
    let title: String
    let detail: String
    let bytes: UInt64
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 8)
            Text(memoryLabel(bytes)).font(.headline).monospacedDigit()
        }.padding(.horizontal, 10)
    }
}

/// What is running in one project: each agent session and command, one click from the terminal tab it is in.
private struct PlacePeek: View {
    let place: Place
    let updated: Date
    let canRest: Bool
    let go: (Int32, String) -> Void
    let rest: () -> Void
    let openHome: () -> Void

    var body: some View {
        // Working sessions first, then the largest.
        let sessions = place.sessions.sorted {
            ($0.claude?.idle == false) != ($1.claude?.idle == false) ? $0.claude?.idle == false : $0.bytes > $1.bytes
        }
        let commands = place.commands
        let due = place.due.reduce(UInt64(0)) { $0 + $1.bytes }
        let able = place.sessions.contains { $0.freezeBlock == nil } || !commands.isEmpty
        let hidden = max(0, sessions.count - 7) + max(0, commands.count - 3)
        VStack(alignment: .leading, spacing: 8) {
            PeekHeader(title: place.id.name, detail: place.summary, bytes: place.project.bytes) {
                Text(place.id.name.prefix(1).uppercased()).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(placeColor(place.id).gradient, in: RoundedRectangle(cornerRadius: 9))
            }
            Divider()
            VStack(spacing: 0) {
                ForEach(sessions.prefix(7)) { session in
                    PeekLine(symbol: "bubble.left.and.text.bubble.right", title: session.title, detail: note(session), bytes: session.bytes,
                             help: "Go to the terminal tab this session is in") { go(session.id.process.pid, session.title) } trailing: { EmptyView() }
                }
                ForEach(commands.prefix(3)) { node in
                    PeekLine(symbol: node.ports.isEmpty ? "terminal" : "server.rack", title: node.name,
                             detail: node.ports.first.map { "Port \($0)" } ?? node.activity, bytes: node.bytes,
                             help: "Go to the terminal tab this command runs in") { go(node.id.pid, node.name) } trailing: { EmptyView() }
                }
            }
            Divider()
            HStack {
                Button(hidden > 0 ? "\(hidden) More in Stasis" : "Open in Stasis", action: openHome).buttonStyle(.link)
                Spacer()
                if due > 0 {
                    Button("Rest \(memoryLabel(due))…", action: rest).buttonStyle(.borderedProminent).disabled(!canRest)
                        .help("Lists what would rest, with what is kept and lost. Nothing stops until you confirm.")
                } else if able {
                    Button("Rest…", action: rest).disabled(!canRest)
                        .help("Lists what could rest here, for you to tick. Nothing stops until you confirm.")
                }
            }.padding(.horizontal, 10)
        }
        .padding(.vertical, 12).padding(.horizontal, 4).frame(width: 430)
    }

    private func note(_ session: AgentSession) -> String {
        if session.claude?.idle == false { return "\(session.agent) · working" }
        guard let since = session.claude?.since else { return session.agent }
        return "\(session.agent) · idle \(ago(updated.timeIntervalSince(since)))"
    }
}

/// A browser's windows, most recently used first: go to one, or rest it.
private struct BrowserPeek: View {
    let entry: AppEntry
    let browser: ProcessNode
    let feed: TabFeed
    let updated: Date
    let quietMinutes: Int
    let canRest: Bool
    /// The windows to offer, the ones to tick, and how many other windows stay open.
    let rest: ([Freezer.Plan.Window], [Freezer.Plan.Window]?, Int) -> Void
    let openTabs: () -> Void
    let setUp: (ChromeProfile) -> Void

    /// Chrome's profiles that do not have the extension, so their windows cannot be listed.
    @State private var absent = [ChromeProfile]()

    private func line(_ window: TabMemory.Window, _ memory: TabMemory) -> Freezer.Plan.Window {
        Freezer.Plan.Window(browser: browser.id, app: entry.app.id, appName: entry.title, window: window.chromeID,
                            title: window.front?.name ?? "Window \(window.id)", tabs: window.tabs.count, hosts: window.hosts,
                            bytes: memory.bytes(in: window))
    }

    private func detail(_ window: TabMemory.Window) -> String {
        var parts = [window.tabs.count == 1 ? "1 tab" : "\(window.tabs.count) tabs"]
        let hosts = window.hosts
        if !hosts.isEmpty { parts.append(hosts.prefix(2).joined(separator: ", ") + (hosts.count > 2 ? " +\(hosts.count - 2)" : "")) }
        if window.tabs.contains(where: \.audible) { parts.append("playing audio") }
        else if let used = window.lastUsed, updated.timeIntervalSince(used) >= 120 { parts.append("used \(ago(updated.timeIntervalSince(used))) ago") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let memory = TabMemory(browser: browser, reports: feed.reports(browser: browser.id.pid, now: updated))
        // Windows that are resting are on the shelf, not in this list.
        let windows = memory.windows.filter { !memory.resting.contains($0.chromeID) }
            .sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        let tabs = windows.reduce(0) { $0 + $1.tabs.count }
        // Any version of the extension can bring a window forward. Only the current one rests it.
        let reachable = windows.filter { window in window.tabs.contains { memory.reachable.contains($0.id) } }
        let ready = windows.filter { window in window.tabs.contains { memory.showable.contains($0.id) } }
        let limit = Double(quietMinutes) * 60
        let quiet = ready.filter { window in
            !window.tabs.contains(where: \.audible) && window.lastUsed.map { updated.timeIntervalSince($0) >= limit } == true
        }
        VStack(alignment: .leading, spacing: 8) {
            PeekHeader(title: entry.title,
                       detail: memory.connected ? (windows.count == 1 ? "1 window" : "\(windows.count) windows") + ", "
                           + (tabs == 1 ? "1 tab" : "\(tabs) tabs") : "Its windows are not listed yet",
                       bytes: entry.app.bytes) {
                Image(nsImage: entry.running?.icon ?? AppIcons.icon(entry.id)).resizable().interpolation(.high)
            }
            Divider()
            if !memory.connected {
                Text("Stasis lists \(entry.title)'s windows through its Tab Map extension. Chrome keeps extensions apart for each profile, so each profile adds it once. After that it keeps itself up to date.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(windows) { window in
                            let able = ready.contains { $0.id == window.id }
                            PeekLine(picture: feed.icon(window.front?.icon).flatMap(NSImage.init(data:)),
                                     title: window.front?.name ?? "Window \(window.id)", detail: detail(window), bytes: memory.bytes(in: window),
                                     help: "Bring this window to the front",
                                     action: reachable.contains { $0.id == window.id } ? { show(window) } : nil) {
                                Button("Rest…") { rest([line(window, memory)], nil, windows.count - 1) }
                                    .controlSize(.small).disabled(!able || !canRest)
                                    .help(Freezer.closesWindows ? "Writes down this window's tabs and closes it. Wake builds it again. You see what is kept and lost first."
                                          : "Unloads every tab in this window and tucks it away, minimised. You see what is kept and lost first.")
                            }
                        }
                    }
                }
                .frame(height: min(CGFloat(windows.count) * 40, 320))
                if memory.outdated {
                    Label("Some profiles run an older Stasis Tab Map, which cannot rest a window. Quit and reopen \(entry.title) once, or reload it at chrome://extensions. After that it keeps itself up to date.",
                          systemImage: "arrow.clockwise.circle")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
                }
            }
            // A profile without the extension has windows that cannot be listed. Each is one short step away.
            ForEach(absent.prefix(4)) { profile in
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.plus").foregroundStyle(.secondary).frame(width: 20)
                    Text(profile.tabMap == .off ? "Stasis Tab Map is turned off in “\(profile.name)”, so its windows are not listed."
                         : "Windows in “\(profile.name)” are not listed yet.")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("Add…") { setUp(profile) }.controlSize(.small)
                        .help("Shows the three steps that add Stasis Tab Map to this profile. It takes about half a minute.")
                }.padding(.horizontal, 10)
            }
            Divider()
            HStack {
                Button(memory.connected ? "Tabs by Memory" : "Set Up in Stasis", action: openTabs).buttonStyle(.link)
                Spacer()
                if !quiet.isEmpty {
                    Button(quiet.count == 1 ? "Rest 1 Quiet Window…" : "Rest \(quiet.count) Quiet Windows…") {
                        rest(ready.map { line($0, memory) }, quiet.map { line($0, memory) }, windows.count - ready.count)
                    }
                    .buttonStyle(.borderedProminent).disabled(!canRest)
                    .help("Lists every window, with the ones not looked at for a while ticked. Nothing changes until you confirm.")
                }
            }.padding(.horizontal, 10)
        }
        .padding(.vertical, 12).padding(.horizontal, 4).frame(width: 470)
        .task {
            // Read off the main thread: Chrome's preference files can be large.
            let ident = TabMapSetup.ident
            let month = Date.now.addingTimeInterval(-30 * 86400)
            absent = await Task.detached { ChromeProfile.all(extension: ident) }.value
                .filter { $0.tabMap != .on && ($0.used ?? .distantPast) > month }
        }
    }

    private func show(_ window: TabMemory.Window) {
        let pid = browser.id.pid
        guard feed.front(window: window.chromeID, browser: pid) else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }
}

/// The steps that add the extension to one Chrome profile. Chrome lets nothing but the person at the keyboard
/// add an extension, so Stasis does everything around that: it opens the right profile, has the address ready,
/// and holds out the folder to drop.
struct ProfileGuide: View {
    let profile: ChromeProfile
    /// The browser's bundle and name.
    let app: String
    let appName: String
    let close: () -> Void
    /// How many profiles are reporting right now.
    let connected: () -> Int

    @State private var opened = false
    @State private var done = false
    @State private var problem: String?
    @State private var before = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app)).resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Stasis Tab Map to “\(profile.name)”").font(.headline)
                    Text("\(appName) keeps extensions apart for each profile, so each profile adds it once. After that it keeps itself up to date.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            step(1, "Open a window in this profile", "Stasis opens one and puts the address of the extensions page on the clipboard.") {
                Button(opened ? "Open Again" : "Open “\(profile.name)”", action: open).buttonStyle(.borderedProminent)
            }
            step(2, "Go to the extensions page", "In that window press ⌘L, then ⌘V, then Return. Turn on Developer mode at the top right, if it is off.") {
                EmptyView()
            }
            step(3, "Drag this onto the page", "Or choose Load unpacked there and pick the folder.") {
                HStack(spacing: 8) {
                    Label("Stasis Tab Map", systemImage: "folder.fill").font(.callout.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .onDrag { NSItemProvider(object: TabMapSetup.folder as NSURL) }
                        .help("Drag this folder onto the extensions page")
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([TabMapSetup.folder]) }.buttonStyle(.link)
                }
            }
            Divider()
            HStack(spacing: 8) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else if done {
                    Label("Added. Its windows appear on the shelf within half a minute.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout)
                } else if opened {
                    ProgressView().controlSize(.small)
                    Text("Waiting for \(appName) to say it is there…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 460)
        .task {
            before = connected()
            let ident = TabMapSetup.ident, id = profile.id
            // The extension reports as soon as it is added. Chrome's own record of it follows a little later.
            while !Task.isCancelled, !done {
                try? await Task.sleep(for: .seconds(2))
                let recorded = await Task.detached { ChromeProfile.all(extension: ident).first { $0.id == id }?.tabMap == .on }.value
                if recorded || connected() > before { done = true }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Color.accentColor, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                control()
            }
        }
    }

    /// Opens a window in the profile. A second launch that names a profile is handed to the browser that is
    /// already running, which opens the window and lets the second one go.
    private func open() {
        do {
            if !TabMapSetup.installed { try TabMapSetup.install() }
        } catch {
            return problem = error.localizedDescription
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("chrome://extensions", forType: .string)
        let launch = NSWorkspace.OpenConfiguration()
        launch.arguments = ["--profile-directory=" + profile.id]
        launch.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: launch) { _, error in
            let text = error?.localizedDescription
            Task { @MainActor in
                problem = text.map { "\(appName) did not open that profile: \($0) Open it from \(appName)'s Profiles menu." }
                opened = true
            }
        }
    }
}

/// A browser window nobody has looked at for a while: go to it, or rest it.
private struct WindowPeek: View {
    let spot: Spot
    let picture: Data?
    let canRest: Bool
    let go: () -> Void
    let rest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PeekHeader(title: spot.title, detail: spot.summary + (spot.quiet.map { " · not looked at for " + ago($0) } ?? ""), bytes: spot.bytes) {
                WindowIcon(page: picture, app: spot.entry.running?.icon ?? AppIcons.icon(spot.entry.id), size: 32)
            }
            HStack {
                Spacer()
                Button("Go to Window", action: go)
                Button("Rest…", action: rest).buttonStyle(.borderedProminent).disabled(!canRest)
                    .help(Freezer.closesWindows ? "Writes down this window's tabs and closes it. Wake builds it again. You see what is kept and lost first."
                          : "Unloads every tab in this window and tucks it away, minimised. Nothing is closed. You see what is kept and lost first.")
            }.padding(.horizontal, 10)
        }
        .padding(.vertical, 12).padding(.horizontal, 4).frame(width: 440)
    }
}

/// An app that has gone unused: go to it, or rest it.
private struct AppPeek: View {
    let entry: AppEntry
    let unused: TimeInterval
    let canRest: Bool
    let go: () -> Void
    let rest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PeekHeader(title: entry.title, detail: "Not used for \(ago(unused))", bytes: entry.app.bytes) {
                Image(nsImage: entry.running?.icon ?? AppIcons.icon(entry.id)).resizable().interpolation(.high)
            }
            HStack {
                Spacer()
                Button("Go to \(entry.title)", action: go)
                Button("Rest…", action: rest).buttonStyle(.borderedProminent).disabled(!canRest)
                    .help("Asks \(entry.title) to quit, so it can save first, and keeps a place for it here. You see what is kept and lost first.")
            }.padding(.horizontal, 10)
        }
        .padding(.vertical, 12).padding(.horizontal, 4).frame(width: 360)
    }
}
