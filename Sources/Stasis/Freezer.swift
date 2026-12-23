import AppKit
import ProcessKit
import SwiftUI

/// Ends things so they can be started again, and remembers how.
@MainActor @Observable
final class Freezer {
    struct Draft: Identifiable {
        let id = UUID()
        let node: ProcessNode
        var title: String
        var command: String
        var note = ""
    }

    private(set) var items = [Frozen]()
    /// Asked to stop, and not gone yet.
    private(set) var stopping = [UUID: Date]()
    /// Conversations that are open somewhere right now.
    private(set) var live = Set<UUID>()
    private(set) var opening = Set<UUID>()
    var problem: String?
    var draft: Draft?
    @ObservationIgnored private let store = FreezerStore()
    /// An unreadable file is left alone, never replaced.
    private(set) var unreadable = false

    init() {
        do { items = try store.load() } catch {
            unreadable = true
            problem = "The freezer file could not be read, so freezing is off. It is unchanged at \(FreezerStore.path)."
        }
    }

    var frozen: [Frozen] { items.filter { $0.resumed == nil }.sorted { $0.frozen > $1.frozen } }
    var resumed: [Frozen] {
        items.filter { $0.resumed != nil }.sorted { ($0.resumed ?? .now) > ($1.resumed ?? .now) }
    }

    func freeze(_ sessions: [AgentSession]) {
        var skipped = [String]()
        for session in sessions {
            guard var item = session.freeze() else { skipped.append(session.title); continue }
            let earlier = items.filter { $0.thread == item.thread }
            item.note = earlier.first { !$0.note.isEmpty }?.note ?? ""
            do { try store.backUp(item) } catch {
                problem = "\(item.title) was left running, because its conversation could not be copied. " + error.localizedDescription
                return
            }
            guard replace(earlier, with: item) else { return store.deleteCopy(item) }
            if Reclaim.end(item.process) {
                stopping[item.id] = .now
                earlier.forEach(store.deleteCopy)
            } else {
                _ = replace([item], with: earlier)
                store.deleteCopy(item)
                skipped.append(item.title)
            }
        }
        if !skipped.isEmpty {
            problem = "Left running, because it changed since the list was drawn: " + skipped.joined(separator: ", ") + "."
        }
    }

    func prepare(_ node: ProcessNode) {
        guard let command = node.launchCommand else {
            problem = "Stasis could not read how \(node.name) was started."
            return
        }
        let folder = (node.directory as NSString).lastPathComponent
        draft = Draft(node: node, title: "\(folder) · \(node.name)", command: command)
    }

    func freeze(_ draft: Draft) {
        let node = draft.node
        guard Reclaim.identity(of: node.id.pid) == node.id else {
            problem = "\(node.name) has already ended."
            return
        }
        let item = Frozen(title: draft.title, directory: node.directory, command: draft.command, note: draft.note,
                          bytes: node.bytes, process: node.id)
        guard replace([], with: item) else { return }
        if Reclaim.end(tree: node) > 0 { stopping[item.id] = .now } else {
            _ = replace([item], with: [])
            problem = "\(node.name) could not be stopped, so it was left as it was."
        }
    }

    /// The record is written before anything ends. If it cannot be, nothing ends.
    private func replace(_ old: [Frozen], with new: Frozen) -> Bool { replace(old, with: [new]) }

    @discardableResult
    private func replace(_ old: [Frozen], with new: [Frozen]) -> Bool {
        let gone = Set(old.map(\.id))
        return write(items.filter { !gone.contains($0.id) } + new)
    }

    private func write(_ next: [Frozen]) -> Bool {
        guard !unreadable else { return false }
        do {
            try store.save(next)
            items = next
            return true
        } catch {
            problem = "The freezer could not be saved. " + error.localizedDescription
            return false
        }
    }

    func update(_ item: Frozen, _ change: (inout Frozen) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        var next = items
        change(&next[i])
        if next != items { _ = write(next) }
    }

    func remove(_ item: Frozen) {
        if replace([item], with: []) { store.deleteCopy(item) }
    }

    func hasCopy(_ item: Frozen) -> Bool { store.hasCopy(item) }

    /// Puts the conversation back if Claude Code has cleaned it up.
    private func restore(_ item: Frozen) -> Bool {
        do { try store.restore(item) } catch {
            problem = "The conversation for \(item.title) could not be put back. " + error.localizedDescription
            return false
        }
        return true
    }

    func copy(_ item: Frozen) {
        guard restore(item) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.line, forType: .string)
    }

    func resume(_ item: Frozen, in terminal: TerminalApp) {
        guard !opening.contains(item.id), restore(item) else { return }
        opening.insert(item.id)
        Task {
            let failure = await terminal.open(item)
            opening.remove(item.id)
            if let failure {
                copy(item)
                problem = "\(terminal.rawValue) did not open a tab. The command is on your clipboard, so you can paste it into any terminal.\n\n" + failure
            } else {
                update(item) { $0.resumed = .now }
            }
        }
    }

    func settle(_ sessions: [AgentSession], at now: Date) {
        for (id, since) in stopping {
            guard let item = items.first(where: { $0.id == id }),
                  Reclaim.identity(of: item.pid) == item.process else {
                stopping[id] = nil
                // Again, now that the session has written its last lines.
                if let item = items.first(where: { $0.id == id }) {
                    do { try store.backUp(item) } catch {
                        problem = "\(item.title) is frozen, but its final copy could not be made. The earlier copy is kept. "
                            + error.localizedDescription
                    }
                }
                continue
            }
            guard now.timeIntervalSince(since) > 15 else { continue }
            stopping[id] = nil
            remove(item)
            problem = "\(item.title) did not stop when asked, so it was left running and taken out of the freezer."
        }
        // The slower background samples carry no sessions.
        guard !sessions.isEmpty else { return }
        live = Set(sessions.compactMap(\.id.thread))
        // Also notices a conversation the user resumed by hand.
        for item in frozen where stopping[item.id] == nil {
            if sessions.contains(where: { $0.id.thread == item.thread && item.thread != nil && $0.id.process != item.process }) {
                update(item) { $0.resumed = now }
            }
        }
    }
}

extension FreezerStore {
    static let path = "~/Library/Application Support/Stasis/freezer.json"
}

/// Where Resume opens a tab. macOS asks once before Stasis may control either app.
enum TerminalApp: String, CaseIterable, Identifiable {
    case ghostty = "Ghostty", terminal = "Terminal"
    var id: Self { self }

    static var installed: [Self] {
        allCases.filter { $0 == .terminal || NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") != nil }
    }

    private var script: String {
        switch self {
        case .ghostty: """
            on run argv
                tell application "Ghostty"
                    set setup to new surface configuration
                    set initial working directory of setup to item 1 of argv
                    set initial input of setup to (item 2 of argv) & linefeed
                    if (count of windows) > 0 then
                        new tab in front window with configuration setup
                    else
                        new window with configuration setup
                    end if
                    activate
                end tell
            end run
            """
        case .terminal: """
            on run argv
                tell application "Terminal"
                    do script (item 2 of argv)
                    activate
                end tell
            end run
            """
        }
    }

    func open(_ item: Frozen) async -> String? { await open(directory: item.directory, line: item.line) }

    /// Nil on success. Values travel as arguments, never as script text.
    func open(directory: String, line: String) async -> String? {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, directory, line]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        return await withCheckedContinuation { done in
            process.terminationHandler = { ended in
                let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                done.resume(returning: ended.terminationStatus == 0 ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: error.localizedDescription)
            }
        }
    }
}
