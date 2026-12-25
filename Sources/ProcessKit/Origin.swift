import Foundation

/// What is known of a Claude Code session from its ID alone, running or not.
package struct SessionTrace: Sendable, Equatable {
    package var title: String?
    package var directory: String?
    /// The process it runs in. Nil once it has ended.
    package var pid: Int32?
    /// When its saved conversation was last written.
    package var written: Date?

    package init(title: String? = nil, directory: String? = nil, pid: Int32? = nil, written: Date? = nil) {
        self.title = title
        self.directory = directory
        self.pid = pid
        self.written = written
    }
}

/// What a process hangs from: what started it, or what macOS runs it for.
package enum Origin: Sendable, Equatable {
    /// launchd starts it on request for an app, as it does a web page process. With no app it is part of macOS.
    case service(app: String?, pid: Int32?)
    /// A launchd job, by its label.
    case job(String)
    /// An app macOS opened, by its bundle identifier.
    case app(String)
    /// Under launchd, with nothing more readable.
    case launchd
    /// Whatever started it has exited. `app` is where it came from, and `session` the agent session that started it,
    /// which is empty when the session is named and nothing of it is left.
    case left(app: String?, pid: Int32?, session: SessionTrace?)
    case tmux
    case terminal(app: String?)
    /// An app started it directly.
    case from(app: String)

    package var isLeft: Bool {
        if case .left = self { return true }
        return false
    }

    /// Carries on from the process's name, as Scout is told it.
    package func sentence(now: Date = .now) -> String {
        let clean = ScoutText.clean
        switch self {
        case .service(let app?, let pid): return "is a service macOS runs for the app \(clean(app))" + (pid.map { " pid \($0)" } ?? "")
        case .service: return "is a macOS program running under launchd"
        case .job(let label): return "runs under launchd in job " + clean(label)
        case .app(let identifier): return "runs under launchd as the app " + clean(identifier)
        case .launchd: return "runs under launchd"
        case .left(let app, let pid, let session):
            return "has no parent left: whatever started it has exited"
                + (app.map { ". It came from the app \(clean($0))" + (pid.map { " pid \($0)" } ?? "") } ?? "")
                + (session.map { ". It was started in " + Self.words($0, now: now) } ?? "")
        case .tmux: return "runs in tmux"
        case .terminal(let app): return "runs in a terminal" + (app.map { " of " + clean($0) } ?? "")
        case .from(let app): return "was started from the app " + clean(app)
        }
    }

    /// A few words for a list. Nil when there is nothing worth a line, as for an app that was simply opened.
    package var label: String? {
        switch self {
        case .service(let app?, _): return "For " + app
        case .service: return "macOS"
        case .job(let label): return "launchd job " + label
        case .app, .launchd: return nil
        case .left(let app, _, let session):
            if let session {
                return "No parent · from " + (session.title.map { "session “\(ScoutText.line($0))”" } ?? "a Claude Code session")
                    + (session.pid == nil ? ", which has ended" : "")
            }
            return "No parent" + (app.map { " · from " + $0 } ?? "")
        case .tmux: return "In tmux"
        case .terminal(let app): return app.map { "In " + $0 } ?? "In a terminal"
        case .from(let app): return "From " + app
        }
    }

    static func words(_ trace: SessionTrace, now: Date) -> String {
        let line = ScoutText.line
        return (trace.title.map { "the Claude Code session \"\(line($0))\"" } ?? "a Claude Code session")
            + (trace.directory.map { " in " + line(($0 as NSString).abbreviatingWithTildeInPath) } ?? "")
            + (trace.pid.map { ", which is still running as pid \($0)" } ?? ", which is no longer running"
                + (trace.written.map { " and last wrote \(ScoutText.span(now.timeIntervalSince($0))) ago" } ?? ""))
    }
}

extension String {
    /// Somewhere macOS clears on its own, where nothing is kept for long.
    package var isTemporaryFolder: Bool {
        ["/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/"].contains { (self + "/").hasPrefix($0) }
    }
}

extension ProcessNode {
    /// What a list says under a row's name: what it hangs from, and for something left on its own how long it has run and where.
    package func originLabel(now: Date = .now) -> String? {
        guard let origin, var text = origin.label else { return nil }
        if origin.isLeft {
            if started > 0 { text += " · started \(ScoutText.span(now.timeIntervalSince1970 - Double(started))) ago" }
            if directory.isTemporaryFolder { text += " · temporary folder" }
        }
        return text
    }
}

/// Reads what a process hangs from.
package enum ScoutOrigin {
    /// Nil when nothing readable is above it.
    package static func live(_ node: ProcessNode) -> Origin? {
        if node.parent == 1 {
            let pid = node.id.pid
            let origin = parentless(owner: AgentProbe.owner(of: pid), service: node.path.contains(".xpc/") || node.path.isSystemPart,
                                    job: AgentProbe.job(pid), readable: !AgentProbe.hidden(pid))
            if case .left(let app, let owner, _) = origin { return .left(app: app, pid: owner, session: started(node)) }
            return origin
        }
        guard node.parent > 1 else { return nil }
        let above = Whereabouts.find(node.parent)
        let app = above.bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        if above.tmux != nil { return .tmux }
        if above.terminal != nil { return .terminal(app: app) }
        return app.map { .from(app: $0) }
    }

    /// What launchd's own children are. It starts services for apps and runs jobs, and it also inherits whatever
    /// outlived its starter, so having it as a parent says little alone. `service` is a part of macOS or of an app
    /// that launchd starts on request. Without a `readable` environment the job cannot be told, so nothing is claimed.
    static func parentless(owner: (name: String, pid: Int32)?, service: Bool, job: String?, readable: Bool = true) -> Origin {
        if service { return .service(app: owner?.name, pid: owner?.pid) }
        if let job, owner == nil { return app(job: job).map { .app($0) } ?? .job(job) }
        if !readable, owner == nil { return .launchd }
        return .left(app: owner?.name, pid: owner?.pid, session: nil)
    }

    /// The agent session something left on its own was started in, when its environment still names one.
    /// The top of a tree can have written over its own, so the first few beneath it are asked too.
    static func started(_ node: ProcessNode, home: String = NSHomeDirectory()) -> SessionTrace? {
        for process in node.flattened.prefix(6) {
            guard let id = AgentProbe.session(process.id.pid) else { continue }
            return AgentProbe.trace(id, home: home, folder: AgentProbe.claudeFolder(process.id.pid)) ?? SessionTrace()
        }
        return nil
    }

    /// The bundle identifier in the label launchd gives an opened app, such as application.com.example.editor.123.456. Nil for other jobs.
    static func app(job: String) -> String? {
        guard job.hasPrefix("application.") else { return nil }
        var pieces = job.split(separator: ".").dropFirst()
        // The label ends in counters, and sometimes an identifier of the launch.
        while let last = pieces.last, last.allSatisfy(\.isNumber) || (last.contains("-") && last.allSatisfy { $0.isHexDigit || $0 == "-" }) {
            pieces = pieces.dropLast()
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: ".")
    }
}
