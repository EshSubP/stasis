import Foundation
import ProcessKit

struct Launch {
    let executable: URL
    let arguments: [String]
    let environment: [String]
    let directory: URL

    static var bridge: URL? {
        guard let bin = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let url = bin.appending(path: "StasisMCP")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    init(agent: ScoutAgent, bridge: URL?, notes: Bool, tabs: Bool, titles: Bool = false, check: Bool) throws {
        guard let binary = agent.executable else { throw CocoaError(.fileNoSuchFile) }
        executable = binary
        let root = URL.applicationSupportDirectory.appending(path: "Stasis/Terminal")
        directory = root.appending(path: "Workspace")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = ["HOME=" + home, "USER=" + NSUserName(), "LANG=en_US.UTF-8", "TERM=xterm-256color",
                   "COLORTERM=truecolor", "SHELL=/bin/zsh", "TMPDIR=" + NSTemporaryDirectory(),
                   "PATH=/opt/homebrew/bin:/usr/local/bin:" + home + "/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        let flags = (notes ? ["--notes"] : []) + (tabs ? ["--chrome-tabs"] : [])
            + (tabs && titles ? ["--chrome-titles"] : [])
        var args: [String]
        switch agent {
        case .codex:
            let profile = root.appending(path: "Codex")
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            env.append("CODEX_HOME=" + profile.path)
            args = ["--no-daemon", "--sandbox", "read-only", "--ask-for-approval", "never",
                    "--disable", "plugins", "--disable", "shell_tool", "--disable", "unified_exec",
                    "--disable", "multi_agent_v2", "-c", "web_search=\"disabled\""]
            if let bridge {
                // A TOML basic string uses the same escaping for quotes and backslashes.
                let path = bridge.path.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let encoded = String(decoding: try JSONEncoder().encode(flags), as: UTF8.self)
                args += ["-c", "mcp_servers.stasis.command=\"\(path)\"",
                         "-c", "mcp_servers.stasis.args=" + encoded]
            }
        case .claude:
            args = ["--restricted", "--strict-mcp-config", "--tools", ""]
            if let bridge {
                let config = ["mcpServers": ["stasis": ["command": bridge.path, "args": flags] as [String: Any]]]
                let data = try JSONSerialization.data(withJSONObject: config)
                args += ["--mcp-config", String(decoding: data, as: UTF8.self)]
            }
        }
        arguments = check ? args + ["--version"] : args
        environment = env
    }
}
