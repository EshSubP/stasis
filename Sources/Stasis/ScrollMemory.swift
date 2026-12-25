import AppKit
import SwiftUI

extension View {
    /// Goes on the content of a screen's scroll view, so Back returns to where the screen was left.
    func remembersScroll() -> some View { background(ScrollMemoryHost()) }
}

private struct ScrollMemoryHost: View {
    /// Absent in the windows that have no Back.
    @Environment(MonitorModel.self) private var model: MonitorModel?

    var body: some View {
        if let model { ScrollMemory(stop: model.here, model: model).accessibilityHidden(true) }
    }
}

/// Leaving a screen removes it, and SwiftUI on macOS 14 has no way to read or set how far a scroll view has moved.
/// So this sits inside the content, finds the scroll view around it, and keeps its place in the model.
private struct ScrollMemory: NSViewRepresentable {
    let stop: MonitorModel.Stop
    let model: MonitorModel

    func makeNSView(context: Context) -> Tracker { Tracker(stop: stop, model: model) }
    func updateNSView(_ view: Tracker, context: Context) {}

    final class Tracker: NSView {
        /// The screen this was made for. It does not change, so a screen on its way out cannot write to the next one.
        private let stop: MonitorModel.Stop
        private weak var model: MonitorModel?
        private var observers = [NSObjectProtocol]()
        /// Where to return to, until the content has been laid out tall enough to get there.
        private var wanted: CGFloat?

        init(stop: MonitorModel.Stop, model: MonitorModel) {
            self.stop = stop
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            // Leaving the window is how a screen goes away, so nothing is left watching after it.
            guard window != nil else { return }
            // The scroll view is in place once this pass of layout ends.
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard observers.isEmpty, let scroll = enclosingScrollView, let model else { return }
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            if let saved = model.scrolls[stop], saved > 0 { wanted = saved }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.moved() }
            })
            if wanted != nil, let document = scroll.documentView {
                document.postsFrameChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.restore(last: false) }
                })
                restore(last: false)
                // A list that came back shorter cannot reach the old place. Go as far as it allows.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.restore(last: true) }
            }
        }

        /// How far the content can be scrolled, and how far it is. Counted from the top either way up.
        private func extent(_ scroll: NSScrollView) -> (limit: CGFloat, offset: CGFloat)? {
            guard let document = scroll.documentView else { return nil }
            let clip = scroll.contentView
            let limit = max(0, document.frame.height - clip.bounds.height)
            return (limit, document.isFlipped ? clip.bounds.minY : limit - clip.bounds.minY)
        }

        private func restore(last: Bool) {
            guard let wanted, let scroll = enclosingScrollView, let document = scroll.documentView,
                  let extent = extent(scroll) else { return }
            guard extent.limit >= wanted - 0.5 || last else { return }
            self.wanted = nil
            let target = min(wanted, extent.limit)
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: document.isFlipped ? target : extent.limit - target))
            scroll.reflectScrolledClipView(clip)
            model?.scrolls[stop] = target
        }

        private func moved() {
            // Layout moves the content while it settles. Only a place the user chose is kept.
            guard wanted == nil, let scroll = enclosingScrollView, let extent = extent(scroll) else { return }
            model?.scrolls[stop] = max(0, extent.offset)
        }
    }
}
