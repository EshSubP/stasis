import Darwin
import Foundation
import MacProbe
import SQLite3

enum AgentKind: Equatable {
    case claude, codex, server, infrastructure
}

struct AgentLaunch {
    var kind: AgentKind
    var session: UUID?

    // Only recognize actual launcher flags, never UUIDs embedded in prompts.
    static func parse(_ args: [Substring], claude: Bool) -> Self {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--" { break }
            if ["-c", "--config", "-C", "--cd", "--model", "-m", "--profile", "-p", "--enable", "--disable"].contains(arg) {
                i += 2
                continue
            }
            if claude {
                if ["--session-id", "--resume", "-r"].contains(arg), i + 1 < args.count,
                   let uuid = UUID(uuidString: String(args[i+1])) { return Self(kind: .claude, session: uuid) }
                if arg.hasPrefix("--session-id=") || arg.hasPrefix("--resume="),
                   let uuid = UUID(uuidString: String(arg.drop(while: { $0 != "=" }).dropFirst())) {
                    return Self(kind: .claude, session: uuid)
                }
                if arg == "--version" || arg == "--help" { return Self(kind: .infrastructure) }
            } else if !arg.hasPrefix("-") {
                if arg == "app-server" { return Self(kind: .server) }
                if ["exec-server", "sandbox", "mcp", "mcp-server", "login", "logout", "completion", "debug", "app", "daemon"].contains(arg) {
                    return Self(kind: .infrastructure)
                }
                break
            }
            i += 1
        }
        return Self(kind: claude ? .claude : .codex)
    }
}

extension Reading {
    var agentCandidate: AgentKind? {
        let file = (path as NSString).lastPathComponent.lowercased()
        if path.contains("/.local/share/claude/versions/") ||
            (["claude", "claude-code"].contains(file) && !path.contains("/Contents/MacOS/Claude")) {
            return .claude
        }
        if ["codex", "codex-cli"].contains(file), !path.hasSuffix("/MacOS/Codex") { return .codex }
        return nil
    }
}

enum AgentProbe {
    // macOS returns argv and environment together. Discard the buffer after each
    // query. Lookups only decode the one field they name.
    private static func inspect<T>(_ pid: Int32, _ body: (Int32, ArraySlice<UInt8>) -> T?) -> T? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 1_048_576 else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0, size > 4,
              let end = data[4..<size].firstIndex(of: 0) else { return nil }
        let count = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0 else { return nil }
        return body(count, data[end..<size].drop(while: { $0 == 0 }))
    }

    static func launch(_ reading: Reading, candidate: AgentKind) -> AgentLaunch? {
        inspect(reading.id.pid) { count, data in
            var rest = data
            var args = [Substring]()
            for i in 0..<min(count, 128) {
                guard let end = rest.firstIndex(of: 0) else { return nil }
                if i > 0 {
                    let arg = rest[..<end]
                    // Long arguments may contain configuration or prompts.
                    args.append(arg.count <= 64 ? Substring(String(decoding: arg, as: UTF8.self)) : "")
                }
                rest = rest[(end+1)...]
            }
            return AgentLaunch.parse(args, claude: candidate == .claude)
        }
    }

    static func workerID(_ pid: Int32) -> UUID? {
        variable("CODEX_THREAD_ID", of: pid, limit: 36).flatMap { UUID(uuidString: $0) }
    }

    /// The folder Claude Code was told to keep its data in. Nil means ~/.claude.
    static func claudeFolder(_ pid: Int32) -> String? {
        variable("CLAUDE_CONFIG_DIR", of: pid, limit: 1024).flatMap { $0.hasPrefix("/") ? $0 : nil }
    }

    /// The full command line. Read only when the user freezes this process.
    static func arguments(_ pid: Int32) -> [String]? {
        inspect(pid) { count, data in
            var rest = data
            var args = [String]()
            for _ in 0..<count {
                guard let end = rest.firstIndex(of: 0) else { return nil }
                args.append(String(decoding: rest[..<end], as: UTF8.self))
                rest = rest[(end+1)...]
            }
            return args
        }
    }

    private static func variable(_ name: String, of pid: Int32, limit: Int) -> String? {
        inspect(pid) { count, data in
            var rest = data
            for _ in 0..<count {
                guard let end = rest.firstIndex(of: 0) else { return nil }
                rest = rest[(end+1)...]
            }
            let key = (name + "=").utf8
            while let end = rest.firstIndex(of: 0) {
                let field = rest[..<end]
                if field.count <= key.count + limit, field.starts(with: key) {
                    return String(decoding: field.dropFirst(key.count), as: UTF8.self)
                }
                rest = rest[(end+1)...]
            }
            return nil
        }
    }

    struct ClaudeMetadata: Decodable {
        let pid: Int32
        let sessionId: UUID
        let procStart: String
        let cwd: String
        var name: String?
        var status: String?
        /// Milliseconds since 1970.
        var statusUpdatedAt: Double?
    }

    static func claude(_ pid: Int32, start: UInt64, home: String, folder: String? = nil) -> ClaudeMetadata? {
        let url = URL(fileURLWithPath: folder ?? home + "/.claude").appendingPathComponent("sessions/\(pid).json")
        guard let data = try? Data(contentsOf: url), data.count < 65536,
              let meta = try? JSONDecoder().decode(ClaudeMetadata.self, from: data), meta.pid == pid else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        guard let date = formatter.date(from: meta.procStart),
              abs(date.timeIntervalSince1970 - Double(start)) < 2 else { return nil }
        return meta
    }

    static func threads(_ pid: Int32, home: String) -> [UUID: String] {
        var locks = [STThreadLock](repeating: STThreadLock(), count: 256)
        let count = locks.withUnsafeMutableBufferPointer { st_thread_locks(pid, $0.baseAddress, Int32($0.count)) }
        var threads: [UUID: String] = [:]
        for var lock in locks.prefix(Int(count)) {
            let path = withUnsafeBytes(of: &lock.path) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let url = URL(fileURLWithPath: path)
            guard url.pathExtension == "lock",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            let root = url.deletingLastPathComponent().deletingLastPathComponent().path
            threads[id] = ""
            guard [home + "/.codex", home + "/.codex-dev"].contains(root) else { continue }
            threads[id] = directory(root, id) ?? ""
        }
        return threads
    }

    // Query only the working directory for a thread whose lock is held open.
    private static func directory(_ root: String, _ id: UUID) -> String? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(root + "/state_5.sqlite", &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT cwd FROM threads WHERE id = ? LIMIT 1", -1, &statement, nil) == SQLITE_OK else { return nil }
        return id.uuidString.lowercased().withCString { value in
            guard sqlite3_bind_text(statement, 1, value, -1, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW, let cwd = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: cwd)
        }
    }
}
