import AppKit
import SwiftUI
import Testing
@testable import Stasis
import ProcessKit

private let gib: UInt64 = 1 << 30

private func snapshot(cpu: Double, used: UInt64) -> Snapshot {
    Snapshot(projects: [], pressure: .normal, used: used, total: 16 * gib, systemCPU: cpu, swapUsed: 0)
}

private func overview(_ snapshot: Snapshot) -> OverviewView {
    let history = (0..<60).map { Double($0 % 7) }
    return OverviewView(snapshot: snapshot, updated: Date(timeIntervalSinceReferenceDate: 0), memory: history.map { $0 * Double(gib) },
                        cpu: history.map { $0 * 10 }, swap: history, open: { _ in }, openProject: { _ in })
}

/// Off screen, with the hosting view inside a plain view rather than as the window's content view.
@MainActor
private func host(_ view: OverviewView) -> (NSWindow, NSHostingView<OverviewView>) {
    let frame = CGRect(x: 0, y: 0, width: 960, height: 680)
    let window = NSWindow(contentRect: frame.offsetBy(dx: -6000, dy: -6000), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let box = NSView(frame: frame)
    window.contentView = box
    let hosting = NSHostingView(rootView: view)
    hosting.frame = box.bounds
    box.addSubview(hosting)
    window.orderFrontRegardless()
    return (window, hosting)
}

@MainActor
private func pixels(_ view: NSView) -> Data {
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    return Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh)
}

/// The figures change at once, with no rolling digits: an animated figure keeps the window drawing frames for about
/// a second after every sample, which cost about ten times the rest of the screen.
@Test @MainActor func overviewShowsANewReadingAtOnce() async throws {
    _ = NSApplication.shared
    let (window, changed) = host(overview(snapshot(cpu: 12.3, used: 8 * gib)))
    let (other, fresh) = host(overview(snapshot(cpu: 47.8, used: 9 * gib)))
    defer { window.close(); other.close() }
    try await Task.sleep(for: .milliseconds(400))
    changed.rootView = overview(snapshot(cpu: 47.8, used: 9 * gib))
    try await Task.sleep(for: .milliseconds(60))
    #expect(pixels(changed) == pixels(fresh))
}
