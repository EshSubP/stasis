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
        case end(ProcessNode, force: Bool)

        var id: String {
            switch self {
            case .quit(let apps): "quit " + apps.map(\.id).joined(separator: "\n")
            case .force(let app, _): "force " + app.id
            case .end(let node, let force): "end \(node.id.pid) \(node.id.start) \(force)"
            }
        }

        var title: String {
            switch self {
            case .quit(let apps): "Quit \(apps.count) " + (apps.count == 1 ? "app?" : "apps?")
            case .force(_, let title): "Force quit \(title)?"
            case .end(let node, let force): (force ? "Force end " : "End ") + node.name + "?"
            }
        }

        var action: String {
            switch self {
            case .quit(let apps): apps.count == 1 ? "Quit" : "Quit \(apps.count) Apps"
            case .force: "Force Quit"
            case .end(_, let force): force ? "Force End" : "End"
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
            case .end(let node, let force):
                let children = node.size - 1
                let subject = children == 0 ? "This process"
                    : "This process and its \(children) " + (children == 1 ? "child" : "children")
                var text = force
                    ? subject + (children == 0 ? " ends" : " end") + " at once, with no chance to save or clean up."
                    : subject + (children == 0 ? " is" : " are") + " asked to stop. Anything unsaved there is lost."
                if node.protection == .agent { text += " An agent is running here, and what it is doing stops." }
                return text + " Footprint: \(memoryLabel(node.bytes))."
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
    private(set) var ending = [ProcessID: Date]()
    /// When each app was last in front. Known only since Stasis started.
    private(set) var lastUsed = [pid_t: Date]()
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
        case .end(let node, let force):
            Reclaim.end(tree: node, force: force)
            ending[node.id] = .now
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
        guard !quitting.isEmpty || !ending.isEmpty else { return }
        let roots = snapshot.projects.flatMap(\.processes)
        let live = Set(roots.map(\.id))
        quitting = quitting.filter { !$0.value.roots.isDisjoint(with: live) && now.timeIntervalSince($0.value.since) < 60 }
        if !ending.isEmpty {
            let alive = Set(roots.flatMap(\.flattened).map(\.id))
            ending = ending.filter { alive.contains($0.key) && now.timeIntervalSince($0.value) < 60 }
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
}
