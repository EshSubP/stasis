import AppKit
import ProcessKit
import SwiftUI

/// What the island is doing, shared by its window and its view.
@MainActor @Observable
final class IslandState {
    /// Grown into the card that lists what rests and what could.
    var open = false
}

/// A piece of black that sits on the notch, where it cannot be seen. Pointing at the notch grows it into a list of
/// what is resting, each with Wake. When memory gets tight it widens by itself, once, to say what could rest.
@MainActor
final class IslandController {
    /// Hears the pointer whichever app is in front.
    private final class Tracker: NSView {
        var hover: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        }

        override func mouseEntered(with event: NSEvent) { hover?(true) }
        override func mouseExited(with event: NSEvent) { hover?(false) }
    }

    private var panel: NSPanel?
    private let state = IslandState()
    private var observer: NSObjectProtocol?
    /// Opening after a short stay, or closing a moment after the pointer leaves.
    private var pending: Task<Void, Never>?
    private weak var surfaces: Surfaces?
    /// Wanted, whether or not a screen with a notch is there to show it on.
    private var wanted = false

    var shown: Bool { panel != nil }

    /// The notch of the built-in screen, in screen coordinates. Nil on a Mac without one, or with its lid closed.
    static var notch: (screen: NSScreen, rect: CGRect)? {
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            let height = screen.safeAreaInsets.top, width = screen.frame.width - left.width - right.width
            guard width > 0 else { continue }
            return (screen, CGRect(x: screen.frame.minX + left.width, y: screen.frame.maxY - height, width: width, height: height))
        }
        return nil
    }

    func show(_ surfaces: Surfaces) {
        self.surfaces = surfaces
        wanted = true
        if observer == nil {
            // The notch comes and goes with the lid and with other screens.
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }
        sync()
    }

    func hide() {
        wanted = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        sync()
    }

    private func sync() {
        guard wanted, let surfaces, let notch = Self.notch else {
            pending?.cancel()
            panel?.close()
            panel = nil
            state.open = false
            surfaces?.model.setWatching("island", false)
            return
        }
        if panel == nil {
            let view = IslandView(surfaces: surfaces, state: state, notch: notch.rect.size) { [weak self] size in self?.fit(size) }
            let host = NSHostingController(rootView: view)
            host.sizingOptions = []
            let panel = ShelfController.Floating(contentRect: notch.rect, styleMask: [.borderless, .nonactivatingPanel],
                                                 backing: .buffered, defer: false)
            let tracker = Tracker()
            tracker.hover = { [weak self] inside in self?.hover(inside) }
            let boxed = ShelfController.boxed(host)
            tracker.addSubview(boxed.view)
            boxed.view.frame = tracker.bounds
            boxed.view.autoresizingMask = [.width, .height]
            let outer = NSViewController()
            outer.view = tracker
            outer.addChild(boxed)
            panel.contentViewController = outer
            panel.isFloatingPanel = true
            // Above the menu bar, which is what the notch sits in.
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            // Black whatever the system's appearance, so its buttons are drawn for a dark ground.
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.setAccessibilityLabel("Stasis notch island")
            self.panel = panel
            surfaces.model.setWatching("island", true)
        }
        panel?.setFrame(notch.rect, display: true)
        panel?.orderFrontRegardless()
    }

    /// Makes the window the size its drawing has become, hung from the top of the screen and centred on the notch.
    private func fit(_ drawn: CGSize) {
        guard let panel, let notch = Self.notch else { return }
        let size = CGSize(width: max(drawn.width.rounded(.up), notch.rect.width), height: max(drawn.height.rounded(.up), notch.rect.height))
        let frame = CGRect(x: (notch.rect.midX - size.width / 2).rounded(), y: notch.screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        guard frame != panel.frame else { return }
        // Growing is shown as it happens. The drawing is already its full size, so the window uncovers it.
        let growing = frame.height > panel.frame.height
        if growing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func hover(_ inside: Bool) {
        pending?.cancel()
        guard state.open != inside else { return }
        // A pointer passing through to the menu bar does not open it, and one that slips off the edge does not close it at once.
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(inside ? 220 : 380)) } catch { return }
            self?.state.open = inside
        }
    }
}

struct IslandView: View {
    let surfaces: Surfaces
    let state: IslandState
    /// The size of the notch itself.
    let notch: CGSize
    /// Says how big the drawing is, so the window can follow.
    let resized: (CGSize) -> Void

    @AppStorage("homeQuietMinutes") private var quietMinutes = 60

    var body: some View {
        let model = surfaces.model
        let reach = Reach(model, quietMinutes: quietMinutes)
        let pressure = model.snapshot?.pressure ?? .unknown
        let tight = pressure == .elevated || pressure == .critical
        // Tight, with something that could rest: it widens to say so, and waits to be pointed at.
        let nudging = tight && !reach.quiet.isEmpty
        let wide = nudging || state.open
        // The two sides are the same width, so the gap between them stays on the notch.
        let side = state.open ? max(96, (Self.cardWidth - notch.width) / 2) : 96
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if wide {
                    ear(alignment: .leading, width: side) {
                        if nudging {
                            Circle().fill(pressure.tint).frame(width: 7, height: 7)
                            Text(reach.quiet.count == 1 ? "1 quiet" : "\(reach.quiet.count) quiet")
                        } else {
                            Image(systemName: "moon.zzz.fill").foregroundStyle(.teal)
                            Text(reach.resting.isEmpty ? "Stasis" : "\(reach.resting.count) resting")
                        }
                    }
                }
                // The notch itself. Nothing drawn here could be seen.
                Color.clear.frame(width: notch.width, height: notch.height)
                if wide {
                    ear(alignment: .trailing, width: side) {
                        if nudging {
                            Text(memoryLabel(reach.quietBytes)).foregroundStyle(pressure.tint)
                        } else if let percent = model.snapshot?.usedPercent {
                            Text("\(percent)%").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { state.open.toggle() }
            if state.open { card(reach, pressure: pressure) }
        }
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: state.open ? 22 : 10, bottomTrailingRadius: state.open ? 22 : 10,
                                                        style: .continuous))
        .environment(\.colorScheme, .dark)
        .environment(model.freezer)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            // On the next turn of the run loop, so a layout never resizes the window it is laying out.
            DispatchQueue.main.async { MainActor.assumeIsolated { resized(size) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain).accessibilityLabel("Stasis")
    }

    /// The strip beside the notch, level with the menu bar.
    private func ear(alignment: Alignment, width: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 5, content: content)
            .font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 12)
            .frame(width: width, height: notch.height, alignment: alignment)
    }

    private static let cardWidth: CGFloat = 476

    private func card(_ reach: Reach, pressure: Pressure) -> some View {
        let model = surfaces.model
        let freezer = model.freezer
        return VStack(alignment: .leading, spacing: 0) {
            if reach.resting.isEmpty && reach.quiet.isEmpty {
                Text("Nothing is resting, and nothing has gone quiet.").font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 12)
            }
            if !reach.resting.isEmpty {
                head("Resting", memoryLabel(reach.restingBytes) + " kept free")
                ForEach(reach.resting.prefix(5)) { item in
                    line(item) {
                        if case .resting(let group) = item.what {
                            if group.items.contains(where: { freezer.stopping[$0.id] != nil }) {
                                Text("Settling…").font(.caption).foregroundStyle(.secondary)
                            } else if group.items.contains(where: { freezer.opening.contains($0.id) }) {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(group.items.count > 1 ? "Wake All" : "Wake") { surfaces.wake(item) }.controlSize(.small)
                            }
                        }
                    }
                }
                if reach.resting.count > 5 {
                    Button("\(reach.resting.count - 5) more in Stasis") { leave { surfaces.openStasis(.freezer) } }
                        .buttonStyle(.link).font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
                }
            }
            if !reach.quiet.isEmpty {
                head("Quiet", memoryLabel(reach.quietBytes) + " could rest")
                ForEach(reach.quiet.prefix(4)) { item in
                    line(item) {
                        Button("Rest…") { leave { surfaces.rest(item) } }.controlSize(.small).disabled(freezer.unreadable)
                            .help("Lists what would rest, with what is kept and lost. Nothing stops until you confirm.")
                    }
                }
            }
            Divider().padding(.top, 8)
            HStack(spacing: 6) {
                Circle().fill(pressure.tint).frame(width: 7, height: 7)
                Text("Memory pressure \(pressure.title.lowercased())").foregroundStyle(.secondary)
                Spacer()
                Button("Open Stasis") { leave { surfaces.openStasis(.home) } }.buttonStyle(.link)
            }
            .font(.callout).padding(.horizontal, 10).padding(.top, 9)
        }
        .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 12)
        .frame(width: Self.cardWidth)
    }

    private func leave(_ then: () -> Void) {
        state.open = false
        then()
    }

    private func head(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 5) {
            Text(title).fontWeight(.semibold)
            Text(detail).monospacedDigit()
        }
        .font(.system(size: 10)).foregroundStyle(.secondary).textCase(.uppercase)
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3)
    }

    private func line(_ item: Reach.Item, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 10) {
            ReachIcon(item: item, feed: surfaces.model.tabFeed, size: 26).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).fontWeight(.medium)
                Text(item.detail).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 8)
            Text(memoryLabel(item.bytes)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            control()
        }
        .padding(.horizontal, 10).frame(height: 42)
    }
}
