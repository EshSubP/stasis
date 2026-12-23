import Foundation

package enum ScoutAgent: String, CaseIterable, Sendable {
    case codex = "Codex"
    case claude = "Claude Code"

    static let directories = ["/opt/homebrew/bin", "/usr/local/bin",
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path, "/usr/bin", "/bin"]

    static func find(_ command: String) -> URL? {
        directories.lazy.map { URL(filePath: $0).appending(path: command) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    package var executable: URL? { Self.find(self == .codex ? "codex" : "claude") }

    var arguments: [String] {
        switch self {
        case .codex:
            ["exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
             "--sandbox", "read-only", "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"",
             "--disable", "shell_tool", "--disable", "unified_exec", "--disable", "plugins",
             "--disable", "multi_agent_v2", "--color", "never", "-"]
        case .claude:
            ["--print", "--safe-mode", "--restricted", "--tools", "", "--strict-mcp-config",
             "--no-session-persistence", "--permission-mode", "dontAsk", "--output-format", "text"]
        }
    }

    /// `claudeFolder` is the Claude Code data folder holding the login, when that is not ~/.claude.
    package func explain(_ report: ScoutReport, focus: ScoutFocus, claudeFolder: String? = nil) async throws -> String {
        guard let executable else { throw ScoutError.unavailable }
        let extra = self == .claude ? claudeFolder.map { ["CLAUDE_CONFIG_DIR": $0] } ?? [:] : [:]
        return try await Self.run(executable, arguments, input: report.prompt(focus), environment: extra)
    }

    static func run(_ executable: URL, _ arguments: [String], input: String, timeout: Duration = .seconds(60),
                    environment: [String: String] = [:]) async throws -> String {
        let (status, data) = try await launch(executable, arguments, input: input, timeout: timeout,
                                              environment: environment, limit: 8192)
        guard status == 0 else { throw ScoutError.failed }
        guard data.count <= 8192, let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !result.isEmpty, result.count <= 2400 else { throw ScoutError.invalid }
        return result
    }

    // Use private, short-lived files so a verbose CLI cannot block on a full pipe.
    /// Returns the exit status and up to `limit` + 1 bytes of output. Runs in `directory`, or in a folder that is removed afterwards.
    static func launch(_ executable: URL, _ arguments: [String], input: String, timeout: Duration,
                       environment: [String: String] = [:], directory: URL? = nil, limit: Int) async throws -> (status: Int32, output: Data) {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let inputURL = folder.appending(path: "request")
        let outputURL = folder.appending(path: "response")
        try Data(input.utf8).write(to: inputURL)
        try Data().write(to: outputURL)
        let request = try FileHandle(forReadingFrom: inputURL)
        let response = try FileHandle(forWritingTo: outputURL)
        defer { try? request.close(); try? response.close() }
        let child = Process()
        child.currentDirectoryURL = directory ?? folder
        child.executableURL = executable
        child.arguments = arguments
        // A CLI that keeps its login in the keychain looks it up by user name.
        child.environment = ["HOME": manager.homeDirectoryForCurrentUser.path, "USER": NSUserName(), "LOGNAME": NSUserName(),
                             "PATH": directories.joined(separator: ":"), "LANG": "en_US.UTF-8"]
            .merging(environment) { $1 }
        child.standardInput = request
        child.standardOutput = response
        child.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try child.run()
        let end = ContinuousClock.now + timeout
        defer { if child.isRunning { child.terminate() } }
        while child.isRunning {
            guard ContinuousClock.now < end else { throw ScoutError.timeout }
            try await Task.sleep(for: .milliseconds(150))
        }
        let reader = try FileHandle(forReadingFrom: outputURL)
        defer { try? reader.close() }
        return (child.terminationStatus, try reader.read(upToCount: limit + 1) ?? Data())
    }
}

enum ScoutError: LocalizedError, Equatable {
    case unavailable, timeout, failed, invalid
    /// What the tool itself said went wrong.
    case told(String)
    var errorDescription: String? {
        switch self {
        case .told(let message): message
        case .unavailable: "CLI unavailable. Install the selected agent or write your own note."
        case .timeout: "The request timed out. Try again later."
        case .failed: "The agent failed. Check your CLI version, sign-in and connection."
        case .invalid: "The response was empty or too long. Try again or write your own note."
        }
    }
}
