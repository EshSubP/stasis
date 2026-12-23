import Darwin
import Foundation

/// Where a process can be seen: its terminal device, the tmux server above it, and the app that hosts it.
package struct Whereabouts: Sendable, Equatable {
    /// The terminal its host gave it, such as /dev/ttys012: the outermost one, since a tool may nest another inside. Nil when it has none.
    package var terminal: String?
    /// What reaches its tmux server, such as ["-L", "work"]. Nil outside tmux.
    package var tmux: [String]?
    /// The main process of the app it runs in, and that app's bundle.
    package var app: Int32?
    package var bundle: String?

    /// Walks up the parents. A terminal reaches its shell through login, which runs as root, so this reads any process.
    package static func find(_ pid: Int32) -> Whereabouts {
        var found = Whereabouts()
        var seen = Set<Int32>()
        var current = pid
        while current > 1, seen.insert(current).inserted {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
            var buffer = [CChar](repeating: 0, count: 4096)
            let length = Int(proc_pidpath(current, &buffer, UInt32(buffer.count)))
            let path = String(decoding: buffer.prefix(max(0, length)).map(UInt8.init(bitPattern:)), as: UTF8.self)
            if let bundle = bundle(path) {
                // Helpers live inside the app's bundle, so the top process with the same bundle is the app.
                guard found.bundle == nil || found.bundle == bundle else { break }
                found.bundle = bundle
                found.app = current
            } else if found.bundle != nil {
                break
            } else {
                if found.tmux == nil, info.kp_eproc.e_tdev != -1, let name = devname(info.kp_eproc.e_tdev, S_IFCHR) {
                    let device = String(cString: name)
                    if device.hasPrefix("ttys") { found.terminal = "/dev/" + device }
                }
                if found.tmux == nil, path.hasSuffix("/tmux") { found.tmux = socket(AgentProbe.arguments(current) ?? []) }
            }
            current = info.kp_eproc.e_ppid
        }
        return found
    }

    /// The outermost .app a path lies in.
    static func bundle(_ path: String) -> String? {
        path.range(of: ".app/Contents/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// The -L or -S option a tmux server was started with. Empty for the default server.
    static func socket(_ arguments: [String]) -> [String] {
        var rest = arguments.dropFirst()
        while let flag = rest.first, flag.hasPrefix("-") {
            rest = rest.dropFirst()
            for key in ["-L", "-S"] where flag.hasPrefix(key) {
                return flag.count > 2 ? [key, String(flag.dropFirst(2))] : rest.first.map { [key, $0] } ?? []
            }
            if ["-f", "-c", "-T"].contains(flag) { rest = rest.dropFirst() }
        }
        return []
    }
}

/// The tmux pane a terminal device belongs to, by tmux's own IDs such as $3, @11 and %17.
package struct TmuxPane: Sendable, Equatable {
    package let socket: [String]
    package let session: String
    package let window: String
    package let pane: String

    // IDs hold no spaces. Names can, and without a language setting tmux prints tabs as underscores.
    package static func find(socket: [String], terminal: String) -> TmuxPane? {
        run(socket + ["list-panes", "-a", "-F", "#{pane_tty} #{session_id} #{window_id} #{pane_id}"])
            .flatMap { parse(panes: $0, terminal: terminal, socket: socket) }
    }

    /// The tmux clients on this server: terminals that are showing one of its sessions now.
    package static func clients(socket: [String]) -> [(pid: Int32, session: String)] {
        parse(clients: run(socket + ["list-clients", "-F", "#{client_pid} #{session_id}"]) ?? "")
    }

    static func parse(panes: String, terminal: String, socket: [String]) -> TmuxPane? {
        panes.split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map(String.init) }
            .first { $0.count == 4 && $0[0] == terminal }
            .map { TmuxPane(socket: socket, session: $0[1], window: $0[2], pane: $0[3]) }
    }

    static func parse(clients: String) -> [(pid: Int32, session: String)] {
        clients.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ")
            return fields.count == 2 ? Int32(fields[0]).map { ($0, String(fields[1])) } : nil
        }
    }

    /// Makes this the pane the session shows. Whoever is attached sees it change.
    package func select() {
        _ = Self.run(socket + ["select-window", "-t", window])
        _ = Self.run(socket + ["select-pane", "-t", pane])
    }

    /// The shell line that shows a session in a terminal, or the server's most recent one.
    package static func attach(socket: [String], session: String? = nil) -> String {
        (["tmux"] + socket + ["attach-session"] + (session.map { ["-t", $0] } ?? [])).map(Shell.quote).joined(separator: " ")
    }

    private static func run(_ arguments: [String]) -> String? {
        guard let tmux = ScoutAgent.find("tmux") else { return nil }
        let process = Process(), output = Pipe()
        process.executableURL = tmux
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
