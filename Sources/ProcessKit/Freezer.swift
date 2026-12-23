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

    package var process: ProcessID { ProcessID(pid, start) }
    package var line: String { "cd \(Shell.quote(directory)) && \(command)" }

    package init(title: String, directory: String, command: String, note: String = "", bytes: UInt64,
                 thread: UUID? = nil, transcript: String? = nil, process: ProcessID, at date: Date = .now) {
        id = UUID()
        self.title = title
        self.directory = directory
        self.command = command
        self.note = note
        self.bytes = bytes
        self.thread = thread
        self.transcript = transcript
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
    /// Why this session cannot be frozen. Nil when it can.
    package var freezeBlock: String? {
        guard let claude, id.thread != nil else { return "Cannot be resumed by Stasis" }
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
                      thread: thread, transcript: claude.transcript, process: id.process)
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
