import Foundation

/// What Claude Code reports about one of its running sessions.
package struct ClaudeState: Sendable {
    package let name: String?
    package let idle: Bool
    /// When the session last changed between working and idle.
    package let since: Date?
    package let directory: String
    /// Its data folder, when that is not ~/.claude.
    package let folder: String?
    /// The conversation is on disk where a resume from the same directory looks for it.
    package var saved: Bool { FileManager.default.fileExists(atPath: transcript) }
    package let transcript: String
    /// Runs directly in a tmux pane, which closes when the session ends.
    package let multiplexed: Bool

    init(_ info: AgentProbe.ClaudeMetadata, folder: String?, home: String, multiplexed: Bool = false) {
        name = info.name
        idle = info.status == "idle"
        since = info.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        directory = info.cwd
        self.folder = folder
        self.multiplexed = multiplexed
        let project = String(info.cwd.unicodeScalars.map {
            $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-"
        })
        transcript = (folder ?? home + "/.claude")
            + "/projects/\(project)/\(info.sessionId.uuidString.lowercased()).jsonl"
    }
}

/// Something that was ended, with what is needed to start it again.
package struct Frozen: Codable, Identifiable, Sendable, Equatable {
    package let id: UUID
    package var title: String
    package let directory: String
    /// A shell command, run from `directory`.
    package var command: String
    package var note: String
    package let frozen: Date
    /// The footprint just before it ended.
    package let bytes: UInt64
    /// The conversation this resumes. Nil for a command, which starts over.
    package let thread: UUID?
    package let pid: Int32
    package let start: UInt64
    package var resumed: Date?
    /// Where Claude Code looks for the conversation.
    package let transcript: String?
    /// The project folder it ran in, which can sit above `directory`. Nil in records made before this was kept.
    package let project: String?
    /// The bundle of the app that opens it again: an app that was quit, or the browser a window was in.
    package let app: String?
    /// The pages of a browser window, in tab order. Nil for anything else.
    package let pages: [Page]?
    /// Which of `pages` was showing.
    package let showing: Int?
    /// The browser profile the window was in, by the name its extension gave it.
    package let profile: String?
    /// The browser's own ID for the window it rests in. It means something only while the browser `pid` is still running.
    package var seat: Int?
    /// The site icons of `pages`, as PNG, by the key a page names. Kept so the window can be drawn while it rests.
    /// Nil for anything else, and in records made before icons were kept.
    package var icons: [String: Data]?
    /// Where the window sat on screen, so it is built again in the same place. Nil when the browser did not say.
    package var place: Place?
    /// The folder of the browser profile the window was in, such as "Profile 3", which is what the browser is told
    /// to open a window there when that profile has none. Nil when it could not be found.
    package var folder: String?
    /// The tab groups of the window, which its pages name. Nil when it had none, and in records made before groups were kept.
    package var groups: [TabGroup]?

    /// A tab group of a browser window: the browser's ID for it when the window rested, which only ties its pages
    /// to it, and what shows on its label.
    package struct TabGroup: Codable, Sendable, Equatable {
        package let id: Int
        package let title: String
        package let color: String
        /// Folded, so that its tabs are hidden.
        package let collapsed: Bool

        package init(id: Int, title: String, color: String, collapsed: Bool = false) {
            self.id = id
            self.title = title
            self.color = color
            self.collapsed = collapsed
        }
    }

    /// Where a browser window sits on screen, in the browser's own terms, and whether it fills it.
    package struct Place: Codable, Sendable, Equatable {
        package let left: Int
        package let top: Int
        package let width: Int
        package let height: Int
        /// "normal", "maximized" or "fullscreen".
        package let state: String

        package init(left: Int, top: Int, width: Int, height: Int, state: String = "normal") {
            self.left = left
            self.top = top
            self.width = width
            self.height = height
            self.state = state
        }
    }

    /// One tab of a browser window that rested.
    package struct Page: Codable, Sendable, Equatable {
        package let url: String
        package let title: String
        package let pinned: Bool
        /// Names its site icon in the window's `icons`. Nil when Chrome had none to give.
        package let icon: String?
        /// The tab group it was in, by that group's ID in the window's `groups`. Nil outside a group.
        package let group: Int?

        package init(url: String, title: String, pinned: Bool = false, icon: String? = nil, group: Int? = nil) {
            self.url = url
            self.title = title
            self.pinned = pinned
            self.icon = icon
            self.group = group
        }

        /// The site, for a line that should not show the whole address.
        package var host: String { URLComponents(string: url)?.host ?? "" }
    }

    package enum Kind: Sendable { case session, command, app, window }

    package var kind: Kind { pages != nil ? .window : app != nil ? .app : thread != nil ? .session : .command }
    package var process: ProcessID { ProcessID(pid, start) }
    package var line: String { "cd \(Shell.quote(directory)) && \(command)" }

    /// What groups it on the shelf and on Home. For a session or command that is its project folder:
    /// the one recorded when it rested, else the deepest of `projects` that holds its folder, else its own folder.
    /// An app stands by itself, and so does each browser window.
    package func home(among projects: [String]) -> String {
        switch kind {
        case .app: return app ?? title
        case .window: return "window " + id.uuidString
        case .session, .command: break
        }
        if let project { return project }
        return projects.filter { directory == $0 || directory.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? directory
    }

    /// An app that was asked to quit. `process` is its main process, watched until it has gone.
    package init(app: String, title: String, note: String = "", bytes: UInt64, process: ProcessID, at date: Date = .now) {
        self.init(title: title, app: app, pages: nil, showing: nil, profile: nil, note: note, bytes: bytes, process: process, at: date)
    }

    /// A browser window that rests. `process` is the browser, which keeps running. The pages are the way back:
    /// a window that closed is built again from them. One that rests where it is, unloaded, has a `seat`,
    /// the browser's ID for it, and the pages are for when that window is lost.
    package init(window title: String, app: String, pages: [Page], showing: Int?, profile: String, seat: Int? = nil,
                 icons: [String: Data]? = nil, place: Place? = nil, folder: String? = nil, groups: [TabGroup]? = nil,
                 note: String = "", bytes: UInt64, process: ProcessID, at date: Date = .now) {
        self.init(title: title, app: app, pages: pages, showing: showing, profile: profile, note: note, bytes: bytes,
                  process: process, at: date)
        self.seat = seat
        self.icons = icons
        self.place = place
        self.folder = folder
        self.groups = groups
    }

    private init(title: String, app: String, pages: [Page]?, showing: Int?, profile: String?, note: String, bytes: UInt64,
                 process: ProcessID, at date: Date) {
        id = UUID()
        self.title = title
        self.app = app
        self.pages = pages
        self.showing = showing
        self.profile = profile
        self.note = note
        self.bytes = bytes
        directory = ""
        command = ""
        thread = nil
        transcript = nil
        project = nil
        pid = process.pid
        start = process.start
        frozen = date
    }

    package init(title: String, directory: String, command: String, note: String = "", bytes: UInt64,
                 thread: UUID? = nil, transcript: String? = nil, project: String? = nil, process: ProcessID,
                 at date: Date = .now) {
        id = UUID()
        self.title = title
        self.directory = directory
        self.project = project
        self.command = command
        self.note = note
        self.bytes = bytes
        self.thread = thread
        self.transcript = transcript
        app = nil
        pages = nil
        showing = nil
        profile = nil
        pid = process.pid
        start = process.start
        frozen = date
    }
}

package enum Shell {
    package static func quote(_ text: String) -> String {
        let plain = !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_./:@%+,=".unicodeScalars.contains($0))
        }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Tools such as npm overwrite their arguments with one readable title and leave the rest empty.
    package static func line(_ args: [String]) -> String {
        if let first = args.first, first.contains(" "), args.dropFirst().allSatisfy(\.isEmpty) {
            return first.trimmingCharacters(in: .whitespaces)
        }
        return args.map(quote).joined(separator: " ")
    }
}

extension AgentSession {
    /// Why this session cannot rest. Nil when it can.
    package var freezeBlock: String? {
        guard let claude, id.thread != nil else { return "Cannot be woken by Stasis" }
        if members.contains(where: { Reclaim.own.contains($0.id.pid) }) { return "Stasis was started from here" }
        if !claude.idle { return "Working" }
        return claude.saved ? nil : "No saved conversation"
    }

    package var title: String {
        if let name = claude?.name, !name.isEmpty { return name }
        return project.isEmpty ? agent : (project as NSString).lastPathComponent
    }

    /// Reads the session again, because it may have started working since the last sample.
    package func freeze() -> Frozen? {
        guard freezeBlock == nil, let claude, let thread = id.thread,
              Reclaim.identity(of: id.process.pid) == id.process, let launched,
              let info = AgentProbe.claude(id.process.pid, start: UInt64(launched.timeIntervalSince1970),
                                           home: NSHomeDirectory(), folder: claude.folder),
              info.sessionId == thread, info.status == "idle", info.cwd == claude.directory else { return nil }
        let kept = Self.kept(AgentProbe.arguments(id.process.pid) ?? [])
        // env skips shell functions and aliases named claude, which may pick another data folder.
        let folder = claude.folder.map { Shell.quote("CLAUDE_CONFIG_DIR=" + $0) } ?? "-u CLAUDE_CONFIG_DIR"
        let command = (["env", folder, "claude"] + kept.map(Shell.quote)
            + ["--resume", thread.uuidString.lowercased()]).joined(separator: " ")
        return Frozen(title: title, directory: claude.directory, command: command, bytes: bytes,
                      thread: thread, transcript: claude.transcript, project: project.isEmpty ? nil : project,
                      process: id.process)
    }

    /// Launch options that still make sense for a resumed session.
    static func kept(_ args: [String]) -> [String] {
        var result = [String]()
        for (i, arg) in args.enumerated() {
            if arg == "--" { break }
            for option in ["--model", "--permission-mode"] {
                if arg == option, i + 1 < args.count { result += [arg, args[i + 1]] }
                if arg.hasPrefix(option + "=") { result.append(arg) }
            }
        }
        return result
    }
}

extension ProcessNode {
    /// A command started from a folder, with no agent, app or shell of its own to lose.
    package var freezable: Bool {
        // Framework builds of Python run from a Python.app that is not an app anyone opened.
        let inApp = path.contains(".app/") && !path.contains(".framework/Versions/") || path.contains("/Contents/Frameworks/")
        return !directory.isEmpty && directory != "/" && !inApp && !isChrome
            && !["zsh", "bash", "sh", "fish", "login", "tmux"].contains(name.lowercased())
            && !name.hasPrefix("-")
            && !flattened.contains { Reading(id: $0.id, parent: 0, name: $0.name, path: $0.path).isAgent }
    }

    package var launchCommand: String? {
        guard Reclaim.identity(of: id.pid) == id, let args = AgentProbe.arguments(id.pid) else { return nil }
        let line = Shell.line(args)
        return line.isEmpty ? nil : line
    }
}

/// A plain JSON file that only the user can read.
package struct FreezerStore {
    let url: URL

    package init(url: URL? = nil) {
        self.url = url ?? URL.applicationSupportDirectory.appending(path: "Stasis/freezer.json")
    }

    package func load() throws -> [Frozen] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Frozen].self, from: Data(contentsOf: url))
    }

    package func save(_ items: [Frozen]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // Claude Code deletes conversations that have not been touched for a while, and a frozen one is not
    // touched. Stasis keeps its own copy, and puts it back if the original has gone.

    private func folder(_ item: Frozen) -> URL {
        url.deletingLastPathComponent().appending(path: "Frozen/\(item.id.uuidString)")
    }

    /// The conversation file, and the folder of the same name that holds its larger results.
    private func parts(_ item: Frozen) -> [(original: URL, copy: URL)] {
        guard let transcript = item.transcript else { return [] }
        let file = URL(fileURLWithPath: transcript)
        return [file, file.deletingPathExtension()].map { ($0, folder(item).appending(path: $0.lastPathComponent)) }
    }

    package func hasCopy(_ item: Frozen) -> Bool {
        parts(item).first.map { FileManager.default.fileExists(atPath: $0.copy.path) } ?? false
    }

    package func backUp(_ item: Frozen) throws {
        let files = FileManager.default
        guard item.transcript != nil else { return }
        let target = folder(item)
        let fresh = target.deletingLastPathComponent().appending(path: "." + item.id.uuidString)
        try? files.removeItem(at: fresh)
        try files.createDirectory(at: fresh, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (i, part) in parts(item).enumerated() where i == 0 || files.fileExists(atPath: part.original.path) {
            try files.copyItem(at: part.original, to: fresh.appending(path: part.copy.lastPathComponent))
        }
        // The previous copy stays until the new one is complete.
        if files.fileExists(atPath: target.path) { _ = try files.replaceItemAt(target, withItemAt: fresh) }
        else { try files.moveItem(at: fresh, to: target) }
    }

    /// Never overwrites. Marks the conversation as used now, so cleanup does not take it as it opens.
    package func restore(_ item: Frozen) throws {
        let files = FileManager.default
        for (i, part) in parts(item).enumerated() {
            if !files.fileExists(atPath: part.original.path) {
                guard i == 0 || files.fileExists(atPath: part.copy.path) else { continue }
                try files.createDirectory(at: part.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: part.copy, to: part.original)
            }
            if i == 0 { try files.setAttributes([.modificationDate: Date.now], ofItemAtPath: part.original.path) }
        }
    }

    package func deleteCopy(_ item: Frozen) { try? FileManager.default.removeItem(at: folder(item)) }
}
