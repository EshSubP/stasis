import Foundation

package enum ScoutAgent: String, CaseIterable, Sendable {
    case codex = "Codex"
    case claude = "Claude Code"

    private static let directories = ["/opt/homebrew/bin", "/usr/local/bin",
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path, "/usr/bin", "/bin"]

    package var executable: URL? {
        let command = self == .codex ? "codex" : "claude"
        return Self.directories.lazy.map { URL(filePath: $0).appending(path: command) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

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

    package func explain(_ report: ScoutReport, focus: ScoutFocus) async throws -> String {
        guard let executable else { throw ScoutError.unavailable }
        return try await Self.run(executable, arguments, input: report.prompt(focus))
    }

    /// One answer to a prompt built by `ScoutQuestion`. Nothing is kept between calls.
    package func ask(_ prompt: String) async throws -> String {
        guard let executable else { throw ScoutError.unavailable }
        return try await Self.run(executable, arguments, input: prompt)
    }

    // Use private, short-lived files so a verbose CLI cannot block on a full pipe.
    static func run(_ executable: URL, _ arguments: [String], input: String, timeout: Duration = .seconds(60)) async throws -> String {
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
        child.currentDirectoryURL = folder
        child.executableURL = executable
        child.arguments = arguments
        child.environment = ["HOME": manager.homeDirectoryForCurrentUser.path,
                             "PATH": directories.joined(separator: ":"), "LANG": "en_US.UTF-8"]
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
        guard child.terminationStatus == 0 else { throw ScoutError.failed }
        let reader = try FileHandle(forReadingFrom: outputURL)
        defer { try? reader.close() }
        let data = try reader.read(upToCount: 8193) ?? Data()
        guard data.count <= 8192, let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !result.isEmpty, result.count <= 2400 else { throw ScoutError.invalid }
        return result
    }
}

enum ScoutError: LocalizedError {
    case unavailable, timeout, failed, invalid
    var errorDescription: String? {
        switch self {
        case .unavailable: "CLI unavailable. Install the selected agent or write your own note."
        case .timeout: "The request timed out. Try again later."
        case .failed: "The agent failed. Check your CLI version, sign-in and connection."
        case .invalid: "The response was empty or too long. Try again or write your own note."
        }
    }
}
