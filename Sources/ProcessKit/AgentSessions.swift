import Foundation

package struct AgentSession: Identifiable, Sendable {
    package struct Key: Hashable, Sendable {
        package let process: ProcessID
        package let thread: UUID?
    }
    package let id: Key
    package let agent: String
    package let project: String
    package let shared: Bool
    package let workerOnly: Bool
    package var launched: Date?
    package var claude: ClaudeState?
    package var members: [ProcessNode] = []
    package var bytes: UInt64 { members.reduce(0) { $0 + $1.bytes } }
    package var cpu: Double? {
        let values = members.compactMap(\.cpu)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
    package static func displayOrder(_ a: AgentSession, _ b: AgentSession) -> Bool {
        if a.id.process.start != b.id.process.start { return a.id.process.start > b.id.process.start }
        if a.id.process.pid != b.id.process.pid { return a.id.process.pid < b.id.process.pid }
        return a.identifier < b.identifier
    }

    package var identifier: String {
        id.thread?.uuidString.lowercased() ?? "PID \(id.process.pid)"
    }
}

struct AgentIndex {
    typealias Key = AgentSession.Key
    var entries: [Key: AgentSession] = [:]
    var owners: [ProcessID: Key] = [:]

    mutating func add(_ process: ProcessID, agent: String, project: String = "",
                      thread: UUID? = nil, shared: Bool = false, workerOnly: Bool = false) {
        let key = Key(process: process, thread: thread)
        entries[key] = AgentSession(id: key, agent: agent, project: project, shared: shared, workerOnly: workerOnly)
        if !workerOnly { owners[process] = key }
    }

    func sessions(_ records: [Int32: Reading]) -> [AgentSession] {
        var results = entries
        for record in records.values {
            var current = record
            // The nearest session boundary owns this PID. A newer parent is a recycled PID.
            while owners[current.id] == nil, let parent = records[current.parent],
                  parent.id.start < current.id.start { current = parent }
            guard let key = owners[current.id] else { continue }
            results[key]?.members.append(ProcessNode(id: record.id, name: record.title,
                path: record.path, directory: record.directory, bytes: record.bytes, cpu: record.cpu,
                activity: "PID \(record.id.pid)"))
        }
        for key in entries.keys {
            if let start = records[key.process.pid]?.startSeconds, start > 0 {
                results[key]?.launched = Date(timeIntervalSince1970: TimeInterval(start))
            }
        }
        return results.values.sorted {
            if $0.shared != $1.shared { return !$0.shared }
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.identifier < $1.identifier
        }
    }

    static func discover(_ records: [Int32: Reading], home: String) -> [AgentSession] {
        var index = AgentIndex()
        var locator = ProjectLocator(home: home)
        var servers = Set<ProcessID>()
        var infrastructure = Set<ProcessID>()
        var threads = [UUID: [Key]]()
        for record in records.values {
            guard let candidate = record.agentCandidate,
                  let launch = AgentProbe.launch(record, candidate: candidate) else { continue }
            var directory = record.directory
            var id = launch.session
            var state: ClaudeState?
            switch launch.kind {
            case .claude:
                let folder = AgentProbe.claudeFolder(record.id.pid)
                if let info = AgentProbe.claude(record.id.pid, start: record.startSeconds, home: home, folder: folder) {
                    id = info.sessionId
                    directory = info.cwd
                    state = ClaudeState(info, folder: folder, home: home,
                                        multiplexed: records[record.parent]?.name.hasPrefix("tmux") == true)
                }
            case .server, .infrastructure, .codex:
                let locks = launch.kind == .infrastructure ? [:] : AgentProbe.threads(record.id.pid, home: home)
                if launch.kind != .codex || locks.count > 1 {
                    servers.insert(record.id)
                    if launch.kind == .infrastructure { infrastructure.insert(record.id) }
                    index.add(record.id, agent: launch.kind == .infrastructure ? "Codex helper" : "Codex server", shared: true)
                    for (thread, cwd) in locks {
                        index.add(record.id, agent: "Codex", project: locator.project(at: cwd)?.path ?? cwd,
                                  thread: thread, workerOnly: true)
                        threads[thread, default: []].append(Key(process: record.id, thread: thread))
                    }
                    continue
                }
                if let lock = locks.first {
                    id = lock.key
                    if !lock.value.isEmpty { directory = lock.value }
                }
            }
            let project = locator.project(at: directory)?.path ?? directory
            index.add(record.id, agent: candidate == .claude ? "Claude Code" : "Codex CLI",
                      project: [home, "/"].contains(project) ? "" : project, thread: id)
            index.entries[Key(process: record.id, thread: id)]?.claude = state
        }
        if !threads.isEmpty {
            let children = Dictionary(grouping: records.values, by: \.parent)
            // macOS can hide a protected shell's tag. Follow its immediate
            // launcher chain until a worker positively identifies its thread.
            func assign(_ record: Reading, depth: Int) {
                guard index.owners[record.id] == nil || infrastructure.contains(record.id) else { return }
                if let uuid = AgentProbe.workerID(record.id.pid) {
                    if let matches = threads[uuid], matches.count == 1, let key = matches.first {
                        index.owners[record.id] = key
                    }
                    return
                }
                guard depth < 6, ["zsh", "bash", "sh", "fish", "env", "sandbox-exec", "swift", "swift-test", "xcrun"].contains(record.name) else { return }
                for child in children[record.id.pid] ?? [] where child.id.start > record.id.start {
                    assign(child, depth: depth + 1)
                }
            }
            for server in servers {
                if infrastructure.contains(server), let record = records[server.pid] {
                    assign(record, depth: 0)
                }
                for child in children[server.pid] ?? [] where child.id.start > server.start {
                    assign(child, depth: 0)
                }
            }
        }
        return index.sessions(records).filter { $0.workerOnly || !$0.members.isEmpty }
    }
}
