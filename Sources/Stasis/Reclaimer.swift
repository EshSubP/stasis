import AppKit
import ProcessKit
import SwiftUI

/// Every action that ends something, and what is still in flight.
@MainActor @Observable
final class Reclaimer {
    /// An action waiting for the user to confirm it.
    enum Request: Identifiable {
        case quit([AppGroup])
        case force(AppGroup, title: String)
        case clear(ProcessNode, force: Bool)
        /// An app from the home screen. It is asked to close, so it can save first.
        case clearApp(AppGroup, title: String)
        /// Everything running in one project. `spared` when Stasis or what launched it was left out.
        case clearProject(name: String, nodes: [ProcessNode], sessions: [AgentSession], spared: Bool)

        var id: String {
            switch self {
            case .quit(let apps): "quit " + apps.map(\.id).joined(separator: "\n")
            case .force(let app, _): "force " + app.id
            case .clear(let node, let force): "clear \(node.id.pid) \(node.id.start) \(force)"
            case .clearApp(let app, _): "clear app " + app.id
            case .clearProject(let name, let nodes, _, _): "clear project \(name) " + nodes.map { "\($0.id.pid)" }.joined(separator: " ")
            }
        }

        var title: String {
            switch self {
            case .quit(let apps): "Quit \(apps.count) " + (apps.count == 1 ? "app?" : "apps?")
            case .force(_, let title): "Force quit \(title)?"
            case .clear(let node, let force): (force ? "Force clear " : "Clear ") + node.name + "?"
            case .clearApp(_, let title): "Clear \(title)?"
            case .clearProject(let name, _, _, _): "Clear everything running in \(name)?"
            }
        }

        var action: String {
            switch self {
            case .quit(let apps): apps.count == 1 ? "Quit" : "Quit \(apps.count) Apps"
            case .force: "Force Quit"
            case .clear(_, let force): force ? "Force Clear" : "Clear"
            case .clearApp, .clearProject: "Clear"
            }
        }

        var message: String {
            switch self {
            case .quit(let apps):
                let bytes = apps.reduce(UInt64(0)) { $0 + $1.bytes }
                return "Each one is asked to close, as with Command–Q, and can ask you to save first. "
                    + "Their footprints add up to \(memoryLabel(bytes))."
            case .force(let app, _):
                let count = app.count == 1 ? "its process ends" : "its \(app.count) processes end"
                return "The app gets no chance to save, and \(count) at once. Unsaved changes are lost."
            case .clear(let node, let force):
                let children = node.size - 1
                let subject = children == 0 ? "This process"
                    : "This process and its \(children) " + (children == 1 ? "child" : "children")
                var text = force
                    ? subject + (children == 0 ? " ends" : " end") + " at once, with no chance to save or clean up."
                    : subject + (children == 0 ? " is" : " are") + " asked to stop. Anything unsaved there is lost."
                text += " Nothing is kept to wake later."
                if node.protection == .agent { text += " An agent is running here, and what it is doing stops." }
                return text + " Footprint: \(memoryLabel(node.bytes))."
            case .clearApp(let app, let title):
                return "\(title) is asked to close, as with Command–Q, and can ask you to save first. "
                    + "Nothing is kept as a shadow. Footprint: \(memoryLabel(app.bytes))."
            case .clearProject(let name, let nodes, let sessions, let spared):
                let count = nodes.reduce(0) { $0 + $1.size }
                var text = count == 1 ? "The one process in \(name) is asked to stop" : "All \(count) processes in \(name) are asked to stop"
                if !sessions.isEmpty {
                    let working = sessions.filter { $0.claude?.idle == false }.count
                    text += ", including " + (sessions.count == 1 ? "1 agent session" : "\(sessions.count) agent sessions")
                    if working > 0 { text += " (\(working) working)" }
                }
                text += ". Nothing is kept as a shadow, so none of it can be woken later, and anything unsaved is lost."
                if spared { text += " Stasis and what started it keep running." }
                return text + " Footprint: \(memoryLabel(nodes.reduce(0) { $0 + $1.bytes }))."
            }
        }
    }

    enum Progress { case quitting, stuck }

    private struct Pending {
        let since: Date
        let roots: Set<ProcessID>
    }

    var request: Request?
    private var quitting = [String: Pending]()
    private(set) var clearing = [ProcessID: Date]()
    /// When each app was last in front. Known only since Stasis started.
    private(set) var lastUsed = [pid_t: Date]()
    @ObservationIgnored private let started = Date.now

    /// How long an app has gone unused, counted from when Stasis started if it has not been in front since.
    func unused(_ pid: pid_t?, at now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(pid.flatMap { lastUsed[$0] } ?? started))
    }
    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let self, let pid = app?.processIdentifier else { return }
            MainActor.assumeIsolated { self.lastUsed[pid] = .now }
        }
    }

    func perform(_ request: Request) {
        switch request {
        case .quit(let apps): quit(apps)
        case .force(let app, _): forceQuit(app)
        case .clear(let node, let force):
            Reclaim.end(tree: node, force: force)
            clearing[node.id] = .now
        case .clearApp(let app, _): quit([app])
        case .clearProject(_, let nodes, _, _):
            for node in nodes {
                Reclaim.end(tree: node)
                // Every line inside the project shows that it is on its way out.
                for member in node.flattened { clearing[member.id] = .now }
            }
        }
    }

    /// Asks an app to close the way Command–Q does. A helper with no app of its own gets a stop signal.
    func quit(_ apps: [AppGroup]) {
        for app in apps {
            for node in app.main.isEmpty ? app.roots : app.main {
                if !app.main.isEmpty, Reclaim.identity(of: node.id.pid) == node.id,
                   let running = NSRunningApplication(processIdentifier: node.id.pid), running.terminate() { continue }
                Reclaim.end(tree: node)
            }
            quitting[app.id] = Pending(since: .now, roots: Set(app.roots.map(\.id)))
        }
    }

    private func forceQuit(_ app: AppGroup) {
        for node in app.roots { Reclaim.end(tree: node, force: true) }
        quitting[app.id] = Pending(since: .now, roots: Set(app.roots.map(\.id)))
    }

    /// An app that is still open after a few seconds is probably asking to save.
    func progress(of app: AppGroup, at now: Date) -> Progress? {
        guard let pending = quitting[app.id] else { return nil }
        return now.timeIntervalSince(pending.since) > 8 ? .stuck : .quitting
    }

    /// Forgets what has gone, and what the user kept open for a minute.
    func settle(_ snapshot: Snapshot, at now: Date) {
        guard !quitting.isEmpty || !clearing.isEmpty else { return }
        let roots = snapshot.projects.flatMap(\.processes)
        let live = Set(roots.map(\.id))
        quitting = quitting.filter { !$0.value.roots.isDisjoint(with: live) && now.timeIntervalSince($0.value.since) < 60 }
        if !clearing.isEmpty {
            let alive = Set(roots.flatMap(\.flattened).map(\.id))
            clearing = clearing.filter { alive.contains($0.key) && now.timeIntervalSince($0.value) < 60 }
        }
    }
}

@MainActor enum AppIcons {
    private static var cache = [String: NSImage]()

    static func icon(_ path: String) -> NSImage {
        if let found = cache[path] { return found }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }

    private static var running = [String: NSImage]()

    /// An app's icon: the open app's own, read once per bundle, since NSRunningApplication.icon makes a new image on every call
    /// and a new image is drawn again from scratch. An app that is not open gets the icon of its file.
    static func icon(of entry: AppEntry) -> NSImage {
        guard let app = entry.running else { return icon(entry.id) }
        let key = app.bundleURL?.path ?? app.executableURL?.path ?? "pid \(app.processIdentifier)"
        if let found = running[key] { return found }
        let image = app.icon ?? icon(entry.id)
        running[key] = image
        return image
    }
}
