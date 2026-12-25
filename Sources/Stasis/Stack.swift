import AppKit
import ProcessKit
import SwiftUI

/// Where the stack fans out from: a point above the Dock tile that was clicked, in the coordinates of its screen's window.
struct StackPlace {
    let screen: NSScreen
    /// The middle of the column of icons, from the screen's left edge.
    let x: CGFloat
    /// How far the lowest icon sits above the screen's bottom edge.
    let lift: CGFloat
    /// Names on the right and a browser's windows on the left, when the right has no room for the windows.
    let flip: Bool

    static let tile: CGFloat = 48, pitch: CGFloat = 64, label: CGFloat = 220, card: CGFloat = 164

    /// How many rows fit above the Dock, keeping one for Open Stasis.
    var rows: Int { max(2, min(9, Int((screen.frame.height - lift - 110) / Self.pitch) - 1)) }
    /// How many of a browser's windows fit side by side.
    var cards: Int {
        let room = flip ? x - Self.tile / 2 - 40 : screen.frame.width - x - Self.tile / 2 - 40
        return max(1, Int((room - 16) / (Self.card + 8)))
    }

    /// The place for a pointer that is on the Dock. Nil when it is anywhere else, as when Stasis was opened from Spotlight.
    static func underPointer() -> StackPlace? {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(pointer) }) else { return nil }
        let dock = "com.apple.dock" as CFString
        let side = CFPreferencesCopyAppValue("orientation" as CFString, dock) as? String ?? "bottom"
        let size = (CFPreferencesCopyAppValue("tilesize" as CFString, dock) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 48
        let frame = screen.frame, free = screen.visibleFrame
        // A hidden Dock takes no room from the screen, so its depth is judged from the size of its tiles.
        let depth = size + 40
        let width = frame.width, half = tile / 2
        switch side {
        case "left":
            guard pointer.x <= max(free.minX, frame.minX + depth) else { return nil }
            // Names sit between the Dock and the icons.
            let edge = max(free.minX - frame.minX, pointer.x - frame.minX + size * 0.6)
            return StackPlace(screen: screen, x: edge + 14 + label + 12 + half, lift: max(14, pointer.y - frame.minY - half), flip: false)
        case "right":
            guard pointer.x >= min(free.maxX, frame.maxX - depth) else { return nil }
            let edge = max(frame.maxX - free.maxX, frame.maxX - pointer.x + size * 0.6)
            return StackPlace(screen: screen, x: width - edge - 14 - label - 12 - half, lift: max(14, pointer.y - frame.minY - half), flip: true)
        default:
            guard pointer.y <= max(free.minY, frame.minY + depth) else { return nil }
            let lift = max(free.minY - frame.minY, pointer.y - frame.minY + size * 0.6) + 16
            let x = pointer.x - frame.minX
            // The windows of a browser go to the side with more room, and the names to the other.
            let flip = x > width / 2
            let low = half + 12 + (flip ? 0 : label), high = width - half - 12 - (flip ? label : 0)
            return StackPlace(screen: screen, x: min(max(x, low), max(low, high)), lift: lift, flip: flip)
        }
    }
}

/// What is resting, fanned out above the Dock icon the way the Downloads stack is. A click on one wakes it.
/// A browser is one row, and its resting windows open sideways from it, a card each.
@MainActor
final class StackController {
    private var panel: NSPanel?
    private var observers = [NSObjectProtocol]()
    private var monitors = [Any]()
    /// When it was last put away. The click that puts it away is often the click on the Dock icon that would open it.
    private var closed = Date.distantPast

    var shown: Bool { panel != nil }

    /// A click on the Dock icon. False when there is nothing to fan out, or the pointer is not on the Dock,
    /// so the click does what it always did.
    func toggle(_ surfaces: Surfaces) -> Bool {
        if panel != nil {
            hide()
            return true
        }
        if Date.now.timeIntervalSince(closed) < 0.6 { return true }
        guard !surfaces.model.freezer.frozen.isEmpty, let place = StackPlace.underPointer() else { return false }
        show(surfaces, at: place)
        return true
    }

    func show(_ surfaces: Surfaces, at place: StackPlace) {
        guard panel == nil else { return }
        let view = StackView(surfaces: surfaces, place: place) { [weak self] in self?.hide() }
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        // The window covers the screen and is clear but for the stack, so the stack can be laid out from one point.
        let panel = ShelfController.Floating(contentRect: place.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false)
        panel.contentViewController = ShelfController.boxed(host)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.setAccessibilityLabel("Stasis stack")
        panel.setFrame(place.screen.frame, display: false)
        self.panel = panel
        // It goes away with any click that is not on it, in this app or another, and with Escape.
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            },
        ]
        let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hide() } }
        }
        let inside = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            let key = event.type == .keyDown
            let escape = key && event.keyCode == 53
            let window = event.window.map(ObjectIdentifier.init)
            // True when the event was Escape, which the stack takes for itself.
            let taken = MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return false }
                if key {
                    if escape { self.hide() }
                    return escape
                }
                if window != ObjectIdentifier(panel) { self.hide() }
                return false
            }
            return taken ? nil : event
        }
        monitors = [outside, inside].compactMap { $0 }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func hide() {
        guard let panel else { return }
        self.panel = nil
        closed = .now
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.close()
    }
}

/// One step of the stack: something that rests, or a browser with its resting windows.
private struct StackRow: Identifiable {
    let id: String
    /// Nil for a browser.
    var item: Reach.Item?
    /// The browser's bundle and name.
    var app = ""
    var name = ""
    var windows = [Reach.Item]()

    /// The most recently rested first, which is the row nearest the Dock. A browser sits where its latest window would.
    static func all(_ resting: [Reach.Item]) -> [StackRow] {
        var rows = [StackRow]()
        for item in resting {
            guard case .resting(let group) = item.what else { continue }
            guard group.kind == .window, let app = group.items.first?.app else {
                rows.append(StackRow(id: item.id, item: item))
                continue
            }
            if let i = rows.firstIndex(where: { $0.item == nil && $0.app == app }) {
                rows[i].windows.append(item)
            } else {
                rows.append(StackRow(id: "browser " + app, app: app,
                                     name: group.items[0].appName.replacingOccurrences(of: "Google ", with: ""), windows: [item]))
            }
        }
        return rows
    }
}

struct StackView: View {
    let surfaces: Surfaces
    let place: StackPlace
    let close: () -> Void

    @AppStorage("homeQuietMinutes") private var quietMinutes = 60
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Fanned out. It starts folded and opens as it appears.
    @State private var out = false
    /// The browser whose windows are showing, once one has been clicked. Until then the lowest one shows its windows.
    @State private var picked: String?
    @State private var chose = false

    private var side: CGFloat { place.flip ? -1 : 1 }

    var body: some View {
        let model = surfaces.model, freezer = model.freezer
        let reach = Reach(model, quietMinutes: quietMinutes)
        let every = StackRow.all(reach.resting)
        let rows = Array(every.prefix(place.rows))
        let wide = chose ? picked : rows.first { $0.item == nil }?.id
        ZStack(alignment: .bottomLeading) {
            // A click beside the stack folds it, as a click in another app does.
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
            VStack(spacing: StackPlace.pitch - StackPlace.tile) {
                step(rows.count) {
                    Button {
                        close()
                        surfaces.openStasis(every.count > rows.count ? .freezer : .home)
                    } label: {
                        Image(systemName: "arrow.up.forward").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                            .frame(width: StackPlace.tile, height: StackPlace.tile)
                            .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: Circle())
                            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                            .overlay(alignment: place.flip ? .leading : .trailing) {
                                pill(every.count > rows.count ? "\(every.count - rows.count) more in Stasis" : "Open Stasis")
                            }
                    }
                    .buttonStyle(StackPress()).accessibilityLabel("Open Stasis, \(reach.resting.count) resting")
                }
                ForEach(Array(rows.enumerated().reversed()), id: \.element.id) { up, row in
                    step(up) {
                        if let item = row.item {
                            one(item, freezer)
                        } else {
                            browser(row, open: wide == row.id)
                        }
                    }
                }
            }
            .fixedSize()
            .offset(x: place.x - StackPlace.tile / 2, y: -place.lift)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .onAppear { out = true }
        .environment(freezer)
    }

    /// One step up the fan. Each leans a little further from the names than the one below, and arrives a moment later.
    private func step(_ up: Int, @ViewBuilder content: () -> some View) -> some View {
        content()
            .offset(x: side * CGFloat(up * up) * 1.8, y: out || reduceMotion ? 0 : 16 + CGFloat(up) * 12)
            .opacity(out || reduceMotion ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.28).delay(Double(up) * 0.018), value: out)
    }

    /// The name beside an icon, white on dark whatever the desktop is, as the Dock labels its own stacks.
    /// The name and nothing else: the stack is for switching, and Stasis has the sizes and the times.
    private func pill(_ name: String) -> some View {
        Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 12).frame(height: 28)
            .frame(maxWidth: StackPlace.label, alignment: place.flip ? .leading : .trailing)
            .fixedSize(horizontal: true, vertical: false)
            .background(Color(white: 0.12).opacity(0.84), in: Capsule())
            .offset(x: -side * (StackPlace.tile + 12))
    }

    private var moon: some View {
        Image(systemName: "moon.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
            .frame(width: 17, height: 17).background(Color.indigo, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)).offset(x: 5, y: -5)
    }

    /// An app or a project's sessions. One click wakes it and folds the stack.
    private func one(_ item: Reach.Item, _ freezer: Freezer) -> some View {
        guard case .resting(let group) = item.what else { return AnyView(EmptyView()) }
        let settling = group.items.contains { freezer.stopping[$0.id] != nil }
        let waking = group.items.contains { freezer.opening.contains($0.id) }
        return AnyView(Button {
            close()
            surfaces.wake(item)
        } label: {
            SwiftUI.Group {
                if !group.isProject, let app = group.items.first?.app {
                    Image(nsImage: AppIcons.icon(app)).resizable().interpolation(.high)
                } else {
                    Text(group.name.prefix(1).uppercased()).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                        .frame(width: StackPlace.tile - 4, height: StackPlace.tile - 4)
                        .background(group.color.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .frame(width: StackPlace.tile, height: StackPlace.tile)
            .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
            .overlay(alignment: .topTrailing) { if settling || waking { ProgressView().controlSize(.mini).offset(x: 5, y: -5) } else { moon } }
            .overlay(alignment: place.flip ? .leading : .trailing) {
                pill(item.name)
            }
        }
        .buttonStyle(StackPress()).disabled(settling || waking)
        .help(group.items.count > 1 ? "Wakes the \(group.items.count) things resting in \(group.name)" : group.items[0].wakeHelp(.chosen))
        .accessibilityLabel(settling ? "\(item.name), settling" : waking ? "\(item.name), waking" : "Wake \(item.name)"))
    }

    /// A browser. A click opens its resting windows sideways, or folds them back.
    private func browser(_ row: StackRow, open: Bool) -> some View {
        let count = row.windows.count == 1 ? "1 window" : "\(row.windows.count) windows"
        return Button {
            chose = true
            picked = open ? nil : row.id
        } label: {
            Image(nsImage: AppIcons.icon(row.app)).resizable().interpolation(.high)
                .frame(width: StackPlace.tile, height: StackPlace.tile)
                .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
                .overlay(alignment: .topTrailing) { moon }
                .overlay(alignment: place.flip ? .leading : .trailing) { pill(row.name) }
        }
        .buttonStyle(StackPress())
        .help(open ? "Folds \(row.name)'s windows away" : "Shows \(row.name)'s resting windows side by side")
        .accessibilityLabel("\(row.name), \(count) resting").accessibilityHint(open ? "Hides its windows" : "Shows its windows")
        // The windows hang level with the icon's foot, on the side away from the names.
        .overlay(alignment: place.flip ? .bottomTrailing : .bottomLeading) {
            if open {
                tray(row).fixedSize().offset(x: side * (StackPlace.tile + 14), y: 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -side * 18)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: open)
    }

    private func tray(_ row: StackRow) -> some View {
        let fit = place.cards
        let shown = row.windows.prefix(row.windows.count > fit ? max(fit - 1, 1) : fit)
        return HStack(alignment: .top, spacing: 8) {
            ForEach(shown) { card($0) }
            if row.windows.count > shown.count {
                Button {
                    close()
                    surfaces.openStasis(.freezer)
                } label: {
                    VStack(spacing: 4) {
                        Text("+\(row.windows.count - shown.count)").font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        Text("in Stasis").font(.caption)
                    }
                    .foregroundStyle(.secondary).frame(width: 70, height: WindowPreview.height)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(StackPress())
            }
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.4)).shadow(color: .black.opacity(0.28), radius: 16, y: 8)
            Glass(material: .hudWindow).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
    }

    /// One resting window of a browser, drawn as the window it was, with its name beneath. A click wakes it.
    private func card(_ item: Reach.Item) -> some View {
        guard case .resting(let group) = item.what, let shadow = group.items.first else { return AnyView(EmptyView()) }
        let freezer = surfaces.model.freezer
        let busy = freezer.stopping[shadow.id] != nil || freezer.opening.contains(shadow.id)
        let pages = shadow.pages ?? []
        var keys = pages.map(\.icon), pictures = shadow.icons ?? [:]
        // A window that rested before icons were kept still has them in Chrome, while it rests there.
        if pictures.isEmpty, let seat = surfaces.model.tabFeed.resting(shadow.id) {
            (keys, pictures) = surfaces.model.tabFeed.icons(for: pages, window: seat.window, browser: seat.browser)
        }
        let marks = keys.map { key in key.flatMap { key in pictures[key].flatMap { SiteIcons.image(key, $0) } } }
        return AnyView(Button {
            close()
            surfaces.wake(item)
        } label: {
            WindowPreview(name: item.name, pages: pages, marks: marks, showing: shadow.showing ?? 0, busy: busy)
        }
        .buttonStyle(StackPress()).disabled(busy)
        .help(shadow.hint + "\n\n" + shadow.wakeHelp(.chosen))
        .accessibilityLabel(busy ? "\(item.name), settling" : "Wake window \(item.name), \(pages.count) tabs"))
    }
}

/// Site icons as pictures, made once each.
@MainActor
private enum SiteIcons {
    private static var made = [String: NSImage]()

    static func image(_ key: String, _ png: Data) -> NSImage? {
        if let image = made[key] { return image }
        guard let image = NSImage(data: png) else { return nil }
        if made.count > 2_000 { made = [:] }
        made[key] = image
        return image
    }
}

/// A resting browser window in small: its tabs along the top, each with its site's icon, and the page that was
/// in front. Nothing is captured from the screen. It is drawn from the addresses, titles and icons the window rested with.
private struct WindowPreview: View {
    let name: String
    let pages: [Frozen.Page]
    /// The site icon of each page. Nil where there is none, and a letter stands in.
    let marks: [NSImage?]
    let showing: Int
    let busy: Bool

    static let width = StackPlace.card, height: CGFloat = 116
    @State private var hovering = false

    /// A site's first letter, on a colour that is the same every time for that site.
    private struct Site {
        let letter: String
        let color: Color

        init(_ page: Frozen.Page) {
            var host = page.host.lowercased()
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let text = host.isEmpty ? page.title : host
            letter = text.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "·"
            let sum = host.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
            color = host.isEmpty ? .gray : Color(hue: Double(sum % 360) / 360, saturation: 0.55, brightness: 0.62)
        }
    }

    @ViewBuilder private func mark(_ i: Int, size: CGFloat) -> some View {
        if marks.indices.contains(i), let image = marks[i] {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        } else {
            letter(pages[i], size: size)
        }
    }

    private func letter(_ page: Frozen.Page, size: CGFloat) -> some View {
        let site = Site(page)
        return Text(site.letter).font(.system(size: size * 0.62, weight: .bold, design: .rounded)).foregroundStyle(.white)
            .frame(width: size, height: size).background(site.color, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }

    var body: some View {
        let front = pages.indices.contains(showing) ? showing : 0
        // The tab in front is always among the few that are drawn.
        let room = 5
        let first = min(max(0, front - room + 1), max(0, pages.count - room))
        let drawn = Array(pages.indices.dropFirst(first).prefix(room))
        let paper = Color(nsColor: .textBackgroundColor)
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 2) {
                    HStack(spacing: 3) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.75)).frame(width: 5, height: 5) }
                    }
                    .padding(.trailing, 4).padding(.bottom, 7)
                    ForEach(drawn, id: \.self) { i in
                        mark(i, size: 11).opacity(i == front ? 1 : 0.75)
                            .frame(width: 19, height: 16)
                            .background(i == front ? paper : .clear,
                                        in: UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5, style: .continuous))
                    }
                    if pages.count > drawn.count {
                        Text("+\(pages.count - drawn.count)").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                            .monospacedDigit().padding(.leading, 2).padding(.bottom, 3)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(height: 22, alignment: .bottom)
                .background(Color.primary.opacity(0.09))
                VStack(alignment: .leading, spacing: 6) {
                    if pages.indices.contains(front) {
                        let page = pages[front]
                        HStack(spacing: 5) {
                            mark(front, size: 14)
                            Text(page.host.isEmpty ? "New tab" : page.host).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(page.title.isEmpty ? name : page.title).font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    // Lines that stand for the rest of the page.
                    ForEach([0.92, 0.7, 0.8], id: \.self) { part in
                        Capsule().fill(Color.primary.opacity(0.09)).frame(width: (Self.width - 20) * part, height: 4)
                    }
                }
                .padding(.horizontal, 10).padding(.top, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(paper)
            }
            .frame(width: Self.width, height: Self.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(hovering ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.16)), lineWidth: hovering ? 2 : 1))
            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
            .overlay {
                // What a click does is said on the window itself while the pointer is on it.
                if hovering || busy {
                    HStack(spacing: 5) {
                        if busy { ProgressView().controlSize(.mini) }
                        Text(busy ? "Settling…" : "Wake")
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(busy ? AnyShapeStyle(Color(white: 0.3)) : AnyShapeStyle(.tint), in: Capsule())
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                }
            }
            Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(width: Self.width - 8)
        }
        .onHover { hovering = $0 }
    }
}

/// A tile lifts a little under the pointer and dips when pressed.
private struct StackPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Lift(configuration: configuration) }

    private struct Lift: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .offset(y: hovering && !reduceMotion ? -2 : 0)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}
