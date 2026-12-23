import Foundation

/// What answers a question in Ask Scout.
package enum ScoutBrain: String, CaseIterable, Sendable {
    case codex = "Codex", claude = "Claude Code", ollama = "Ollama"

    /// Model names offered without asking the tool. Ollama's come from `ScoutOllama.models()`.
    package var models: [String] { self == .claude ? ["haiku", "sonnet", "opus"] : [] }
    /// Runs on this Mac, so nothing is sent anywhere.
    package var local: Bool { self == .ollama }

    package var installed: Bool {
        switch self {
        case .codex: ScoutAgent.codex.executable != nil
        case .claude: ScoutAgent.claude.executable != nil
        case .ollama: ScoutAgent.find("ollama") != nil || FileManager.default.fileExists(atPath: "/Applications/Ollama.app")
        }
    }

    /// Answers one question. A session that matches the tool, model and login is continued, so only the
    /// question is sent. Otherwise the rules, readings and earlier turns go along and a new session starts.
    package func ask(facts: [String], question: String, earlier: [(question: String, answer: String)] = [],
                     model: String = "", session: ScoutSession? = nil, claudeFolder: String? = nil) async throws -> ScoutReply {
        let resumed = session.flatMap { $0.brain == self && $0.model == model && (self != .claude || $0.folder == claudeFolder) ? $0 : nil }
        let full = ScoutQuestion.prompt(facts: facts, question: question, earlier: earlier)
        let input = resumed == nil ? full : ScoutQuestion.prompt(facts: [], question: question, rules: false)
        let folder = try ScoutSession.workspace()
        switch self {
        case .ollama:
            return ScoutReply(text: Self.clip(try await ScoutOllama.chat(model: model, prompt: full)), session: nil)
        case .claude:
            guard let executable = ScoutAgent.claude.executable else { throw ScoutError.unavailable }
            let id = resumed?.id ?? UUID().uuidString.lowercased()
            let arguments = ["--print", "--safe-mode", "--restricted", "--tools", "", "--strict-mcp-config",
                             "--permission-mode", "dontAsk", "--output-format", "text"]
                + (model.isEmpty ? [] : ["--model", model]) + (resumed == nil ? ["--session-id", id] : ["--resume", id])
            let (status, data) = try await ScoutAgent.launch(executable, arguments, input: input, timeout: .seconds(90),
                environment: claudeFolder.map { ["CLAUDE_CONFIG_DIR": $0] } ?? [:], directory: folder, limit: 65536)
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // Claude Code prints its own reason on one line, such as a login that ran out.
            guard status == 0 else { throw text.isEmpty || text.count > 300 ? ScoutError.failed : ScoutError.told(text) }
            guard !text.isEmpty else { throw ScoutError.invalid }
            return ScoutReply(text: Self.clip(text), session: ScoutSession(brain: self, model: model, id: id, folder: claudeFolder))
        case .codex:
            guard let executable = ScoutAgent.codex.executable else { throw ScoutError.unavailable }
            let limits = ["--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
                          "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"", "-c", "sandbox_mode=\"read-only\"",
                          "--disable", "shell_tool", "--disable", "unified_exec", "--disable", "plugins", "--disable", "multi_agent_v2"]
            let arguments = (resumed.map { ["exec", "resume", $0.id] } ?? ["exec"]) + limits
                + (model.isEmpty ? [] : ["--model", model]) + ["--json", "-"]
            let (_, data) = try await ScoutAgent.launch(executable, arguments, input: input, timeout: .seconds(90),
                                                        directory: folder, limit: 1_048_576)
            let events = Self.codexEvents(data)
            guard let text = events.text, !text.isEmpty else { throw events.problem.map(ScoutError.told) ?? ScoutError.failed }
            let id = events.thread ?? resumed?.id
            return ScoutReply(text: Self.clip(text), session: id.map { ScoutSession(brain: self, model: model, id: $0, folder: nil) })
        }
    }

    static func clip(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 4000 ? trimmed : String(trimmed.prefix(4000)) + "…"
    }

    /// Reads the lines `codex exec --json` prints: the session, the final message, and any error it reports.
    static func codexEvents(_ data: Data) -> (thread: String?, text: String?, problem: String?) {
        var thread: String?, text: String?, problem: String?
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "thread.started": thread = event["thread_id"] as? String
            case "error": problem = event["message"] as? String
            case "item.completed":
                if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message" {
                    text = item["text"] as? String
                }
            default: break
            }
        }
        return (thread, text, problem)
    }
}

/// A conversation the tool keeps on disk, which can be opened in a terminal.
package struct ScoutSession: Sendable, Equatable {
    package let brain: ScoutBrain
    package let model: String
    package let id: String
    /// The Claude Code data folder it was saved under, when that is not ~/.claude.
    package let folder: String?

    /// Where Scout's conversations run, so the tools find them again. It holds no files of its own.
    package static func workspace() throws -> URL {
        let url = URL.applicationSupportDirectory.appending(path: "Stasis/Scout")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Continues the conversation when run from `workspace()`. Nil when the tool keeps none.
    package var command: String? {
        switch brain {
        case .claude:
            let home = folder.map { Shell.quote("CLAUDE_CONFIG_DIR=" + $0) } ?? "-u CLAUDE_CONFIG_DIR"
            return "env \(home) claude --resume \(Shell.quote(id))"
        case .codex: return "codex resume \(Shell.quote(id))"
        case .ollama: return nil
        }
    }
}

package struct ScoutReply: Sendable {
    package let text: String
    package let session: ScoutSession?
}

/// Models served by the Ollama app on this Mac.
package enum ScoutOllama {
    private static let base = "http://127.0.0.1:11434"

    private static func send(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: base + path)!, timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw (object["error"] as? String).map(ScoutError.told) ?? ScoutError.failed
        }
        return object
    }

    /// Installed models, smallest first. Empty when Ollama is not running.
    package static func models() async -> [String] {
        guard let reply = try? await send("/api/tags", timeout: 3), let list = reply["models"] as? [[String: Any]] else { return [] }
        return list.sorted { ($0["size"] as? Int ?? 0) < ($1["size"] as? Int ?? 0) }.compactMap { $0["name"] as? String }
    }

    static func chat(model: String, prompt: String) async throws -> String {
        guard !model.isEmpty else { throw ScoutError.told("Pick an Ollama model first.") }
        let reply: [String: Any]
        do {
            reply = try await send("/api/chat", body: ["model": model, "stream": false,
                                                       "messages": [["role": "user", "content": prompt]]], timeout: 180)
        } catch let error as ScoutError { throw error
        } catch is CancellationError { throw CancellationError()
        } catch let error as URLError where error.code == .cancelled { throw CancellationError()
        } catch let error as URLError where error.code == .timedOut { throw ScoutError.timeout
        } catch { throw ScoutError.told("Ollama is not running. Open the Ollama app and try again.") }
        guard let text = (reply["message"] as? [String: Any])?["content"] as? String, !text.isEmpty else { throw ScoutError.invalid }
        return text
    }
}
