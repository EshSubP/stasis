import AppKit
import ProcessKit

/// Runs AppleScript. Values travel as arguments, never as script text.
func appleScript(_ script: String, _ arguments: [String] = []) async -> (output: String, problem: String?) {
    await Task.detached {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return ("", error.localizedDescription) }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (text.trimmingCharacters(in: .newlines),
                process.terminationStatus == 0 ? nil : complaint.trimmingCharacters(in: .whitespacesAndNewlines))
    }.value
}

/// Brings the place a process runs in to the front: its exact terminal tab where that can be told, or else the nearest thing.
enum Jump {
    /// Nil when something was shown. `titles` are what its tab may be called, such as a conversation title.
    static func go(to pid: Int32, titles: [String] = [], terminal: TerminalApp) async -> String? {
        var place = Whereabouts.find(pid)
        var titles = titles
        if let socket = place.tmux {
            let pane = place.terminal.flatMap { TmuxPane.find(socket: socket, terminal: $0) }
            let clients = TmuxPane.clients(socket: socket)
            if let pane, let watching = clients.first(where: { $0.session == pane.session }) {
                pane.select()
                place = Whereabouts.find(watching.pid)
            } else if let other = clients.first {
                // Its session is not on screen, but this tmux is. That tab comes forward as it is.
                place = Whereabouts.find(other.pid)
            } else {
                // Nothing shows this tmux, so a new tab attaches to its session, or to the latest one.
                pane?.select()
                return await terminal.open(directory: NSHomeDirectory(), line: TmuxPane.attach(socket: socket, session: pane?.session))
            }
            titles = []
        }
        guard let app = place.app, let bundle = place.bundle else { return "It is not running in a terminal tab or an app window." }
        if let device = place.terminal {
            switch Bundle(path: bundle)?.bundleIdentifier {
            case "com.mitchellh.ghostty": if await ghostty(device, titles) { return nil }
            case "com.apple.Terminal": if await appleTerminal(device) { return nil }
            default: break
            }
        }
        // The tab could not be told, or the app does not say which window holds it. The app comes forward as it is.
        let shown = await MainActor.run { NSRunningApplication(processIdentifier: app)?.activate() ?? false }
        return shown ? nil : "\(URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent) could not be brought forward."
    }

    /// Ghostty's terminals by ID, with their titles.
    private static func ghosttyTitles() async -> [String: String]? {
        let (text, problem) = await appleScript("""
            tell application "Ghostty"
                set ids to id of every terminal
                set names to name of every terminal
            end tell
            set AppleScript's text item delimiters to (character id 31)
            return (ids as text) & (character id 30) & (names as text)
            """)
        let halves = text.split(separator: "\u{1E}", omittingEmptySubsequences: false)
        guard problem == nil, halves.count == 2 else { return nil }
        let ids = halves[0].split(separator: "\u{1F}", omittingEmptySubsequences: false)
        let names = halves[1].split(separator: "\u{1F}", omittingEmptySubsequences: false)
        guard ids.count == names.count else { return nil }
        return Dictionary(zip(ids.map(String.init), names.map(String.init))) { first, _ in first }
    }

    /// False when the tab could not be found, such as when Stasis may not control Ghostty.
    private static func ghostty(_ device: String, _ titles: [String]) async -> Bool {
        guard let before = await ghosttyTitles() else { return false }
        // Claude Code titles its tab with a status mark and the conversation title.
        let named = before.filter { _, name in
            let parts = name.split(separator: " ", maxSplits: 1)
            let plain = parts.count == 2 && parts[0].count == 1 && parts[0].allSatisfy { !$0.isLetter && !$0.isNumber } ? String(parts[1]) : name
            return titles.contains(plain)
        }
        var target = named.count == 1 ? named.first?.key : nil
        if target == nil {
            // Ghostty does not say which device a tab holds. So the tab is given a one-off title
            // through its device, found by that title, and given its own title back.
            let marker = "stasis-" + UUID().uuidString
            guard write("\u{1B}]2;\(marker)\u{07}", to: device) else { return false }
            for _ in 0..<8 where target == nil {
                try? await Task.sleep(for: .milliseconds(120))
                target = await ghosttyTitles()?.first { $0.value == marker }?.key
            }
            let old = target.flatMap { before[$0] } ?? ""
            _ = write("\u{1B}]2;\(String(old.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))\u{07}", to: device)
        }
        guard let target else { return false }
        return await appleScript("""
            on run argv
                tell application "Ghostty"
                    focus (first terminal whose id is (item 1 of argv))
                    activate
                end tell
            end run
            """, [target]).problem == nil
    }

    private static func appleTerminal(_ device: String) async -> Bool {
        let (found, problem) = await appleScript("""
            on run argv
                tell application "Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is (item 1 of argv) then
                                set selected of t to true
                                set index of w to 1
                                activate
                                return "found"
                            end if
                        end repeat
                    end repeat
                end tell
                return ""
            end run
            """, [device])
        return problem == nil && found == "found"
    }

    /// Writes to a terminal of the user's own, without taking it over or waiting on it.
    private static func write(_ text: String, to device: String) -> Bool {
        guard device.wholeMatch(of: /\/dev\/ttys\d+/) != nil else { return false }
        let file = open(device, O_WRONLY | O_NOCTTY | O_NONBLOCK)
        guard file >= 0 else { return false }
        defer { close(file) }
        let bytes = Array(text.utf8)
        return Darwin.write(file, bytes, bytes.count) == bytes.count
    }
}
