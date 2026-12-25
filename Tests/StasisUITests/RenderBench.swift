import AppKit
import SwiftUI
import Testing
import Darwin
@testable import Stasis
import ProcessKit

// Main-thread CPU per sample tick, with the app's real screens rendered offscreen in a window and fed real snapshots.
// Skipped unless RENDER_BENCH is set, because it samples this Mac and takes a while:
//   RENDER_BENCH=home-real,home-huge swift test -c release -Xswiftc -enable-testing --filter RenderBench
// RENDER_BENCH holds any of home-same, home-real, home-huge, companion (or "all"). TICKS sets the ticks, SPIN the seconds between them.
// RENDER_PNG=<folder> also writes Home as PNGs, from a snapshot with steady numbers, to compare two builds by eye.

private let env = ProcessInfo.processInfo.environment

/// CPU time of the calling thread, in milliseconds.
private func threadCPU() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1e6
}

private func count(_ n: ProcessNode) -> Int { 1 + n.children.reduce(0) { $0 + count($1) } }

/// Copies a node and its children. A salt makes new ids; steady replaces the numbers that change from one sample to the next.
private func clone(_ n: ProcessNode, salt: UInt64 = 0, dir: String? = nil, steady: Bool = false) -> ProcessNode {
    let bytes = steady ? UInt64(n.name.utf8.count % 9 + 1) * 37_000_000 : n.bytes
    return ProcessNode(id: ProcessID(n.id.pid &+ Int32(salt * 100_000 % 2_000_000_000), n.id.start &+ salt), name: n.name, path: n.path,
                       directory: dir ?? n.directory, bytes: bytes, cpu: steady ? 0 : n.cpu, ports: n.ports, activity: n.activity,
                       protection: n.protection, children: n.children.map { clone($0, salt: salt, dir: dir, steady: steady) },
                       chromeRole: n.chromeRole, chromeClient: n.chromeClient, parent: n.parent, started: n.started,
                       compressed: steady ? 0 : n.compressed)
}

/// 300 project folders and about 5,000 more processes, built from the real snapshot's nodes.
private func huge(from real: Snapshot) -> Snapshot {
    let pool = real.projects.flatMap(\.processes)
    var projects = [Project]()
    for i in 0..<300 {
        let dir = "/Users/bench/Dev/project\(i)"
        var nodes = [ProcessNode]()
        var j = i, c = 0
        while c < 16 { let n = clone(pool[j % pool.count], salt: UInt64(i * 1000 + j), dir: dir); nodes.append(n); c += count(n); j += 7 }
        projects.append(Project(.project(dir), nodes))
    }
    projects += real.projects.filter { $0.id.path == nil }
    return Snapshot(projects: projects, pressure: real.pressure, used: real.used, total: real.total, sessions: real.sessions,
                    systemCPU: real.systemCPU, swapUsed: real.swapUsed, resources: real.resources, compressor: real.compressor)
}

/// The same processes with numbers that do not move, so two builds draw the same picture.
private func steady(_ real: Snapshot) -> Snapshot {
    Snapshot(projects: real.projects.map { Project($0.id, $0.processes.map { clone($0, steady: true) }) }, pressure: .normal,
             used: 20_000_000_000, total: 48_000_000_000, sessions: real.sessions, systemCPU: 10, swapUsed: 0,
             resources: real.resources, compressor: real.compressor)
}

private func processCount(_ s: Snapshot) -> Int { s.projects.flatMap(\.processes).reduce(0) { $0 + count($1) } }

/// The hosting view sits in a plain view: as a window's content view, resizing the window recurses.
@MainActor
private func host(_ view: some View, size: CGSize) -> (NSWindow, NSView) {
    let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: size.width, height: size.height),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let box = NSView(frame: CGRect(origin: .zero, size: size))
    window.contentView = box
    let hosting = NSHostingView(rootView: view)
    hosting.frame = box.bounds
    hosting.autoresizingMask = [.width, .height]
    box.addSubview(hosting)
    window.orderFrontRegardless()
    return (window, hosting)
}

/// Lets the run loop go for a while, and returns the main thread's CPU spent meanwhile.
@MainActor
private func spin(_ seconds: Double) async -> Double {
    let start = threadCPU()
    try? await Task.sleep(for: .seconds(seconds))
    return threadCPU() - start
}

@MainActor
private func screen(_ name: String, model: MonitorModel, controller: CompanionController) -> (AnyView, CGSize) {
    if name.hasPrefix("companion") {
        return (AnyView(CompanionView(model: model, surfaces: controller.surfaces, close: {}, open: { _, _ in })
            .environment(model.scout).environment(model.reclaimer).environment(model.freezer).environment(model)),
                CGSize(width: 360, height: 600))
    }
    return (AnyView(MonitorWindow(controller: controller, model: model).frame(width: 960, height: 680)), CGSize(width: 960, height: 680))
}

@MainActor
private func makeModel(_ first: Snapshot) -> (MonitorModel, CompanionController) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "render-bench-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let freezer = Freezer(store: FreezerStore(url: env["BENCH_FREEZER"].map { URL(fileURLWithPath: $0) } ?? folder.appending(path: "freezer.json")))
    let model = MonitorModel(freezer: freezer, snapshot: first)
    return (model, CompanionController(model: model))
}

@MainActor
private func bench(_ name: String, snapshots: [Snapshot], ticks: Int) async {
    let (model, controller) = makeModel(snapshots[0])
    let (view, size) = screen(name, model: model, controller: controller)
    let (window, _) = host(view, size: size)
    _ = await spin(1.5)
    let idle = await spin(1.0)
    let gap = Double(env["SPIN"] ?? "") ?? 0.4
    var costs = [Double]()
    for t in 0..<ticks {
        let start = threadCPU()
        model.apply(snapshots[t % snapshots.count])
        let applied = threadCPU() - start
        costs.append(applied + (await spin(gap)) - idle * gap)
    }
    costs.sort()
    print(String(format: "BENCH %@: %d processes; per tick main-thread CPU median %.1f ms, p90 %.1f ms, min %.1f ms", name,
                 processCount(snapshots[0]), costs[costs.count / 2], costs[costs.count * 9 / 10], costs[0]))
    window.close()
}

@MainActor
private func picture(_ snapshot: Snapshot, height: CGFloat, scroll: CGFloat, to file: URL) async {
    let (model, controller) = makeModel(snapshot)
    let size = CGSize(width: 960, height: height)
    let (window, hosting) = host(MonitorWindow(controller: controller, model: model).frame(width: size.width, height: size.height)
        .transaction { $0.disablesAnimations = true }, size: size)
    _ = await spin(2)
    if scroll > 0, let scroller = hosting.firstScrollView() {
        scroller.contentView.scroll(to: NSPoint(x: 0, y: scroll))
        scroller.reflectScrolledClipView(scroller.contentView)
        _ = await spin(1)
    }
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: file)
    print("BENCH wrote \(file.path)")
    window.close()
}

private extension NSView {
    func firstScrollView() -> NSScrollView? {
        for sub in subviews {
            if let found = sub as? NSScrollView ?? sub.firstScrollView() { return found }
        }
        return nil
    }
}

@Test(.enabled(if: env["RENDER_BENCH"] != nil || env["RENDER_PNG"] != nil)) @MainActor
func renderBench() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let monitor = Monitor()
    _ = await monitor.sample(includeAgents: true, recordHistory: false, origins: true)
    var real = [Snapshot]()
    for _ in 0..<4 {
        real.append(await monitor.sample(includeAgents: true, recordHistory: false, origins: true))
        try await Task.sleep(for: .milliseconds(300))
    }
    print("BENCH real snapshot: \(real[0].projects.count) groups, \(processCount(real[0])) processes")
    if let folder = env["RENDER_PNG"] {
        let dir = URL(fileURLWithPath: folder)
        let still = steady(real[0])
        await picture(still, height: 680, scroll: 0, to: dir.appending(path: "home-top.png"))
        await picture(still, height: 3000, scroll: 0, to: dir.appending(path: "home-tall.png"))
        await picture(still, height: 680, scroll: 900, to: dir.appending(path: "home-scrolled.png"))
    }
    guard let which = env["RENDER_BENCH"] else { return }
    let ticks = Int(env["TICKS"] ?? "") ?? 12
    let all = which == "all"
    if all || which.contains("home-same") { await bench("home-same", snapshots: [real[0]], ticks: ticks) }
    if all || which.contains("home-real") { await bench("home-real", snapshots: real, ticks: ticks) }
    if all || which.contains("companion") { await bench("companion-real", snapshots: real, ticks: ticks) }
    if all || which.contains("home-huge") { await bench("home-huge", snapshots: [huge(from: real[0])], ticks: max(4, ticks / 3)) }
}
