import Foundation

// Only inspect ancestors of observed working directories. Never enumerate the home folder.
// A workspace (e.g. ~/Dev) can itself be a Git checkout containing unrelated projects.
struct ProjectLocator {
    let home: String
    var cache = [String: Group]()
    private let containers = Set(["dev", "developer", "code", "projects", "repos", "src", "workspace", "work"])
    private let excluded = Set(["library", "desktop", "downloads", "documents", "movies", "music", "pictures", "applications"])
    private let markers = [".git", "Package.swift", "package.json", "Cargo.toml", "pyproject.toml",
                           "go.mod", "Gemfile", "pom.xml", "build.gradle", "requirements.txt"]

    /// An agent session started in a folder that is no project, such as a workspace holding several,
    /// makes that folder its place. Anything else there has no project.
    mutating func project(at cwd: String, session: Bool = false) -> Group? {
        guard cwd.hasPrefix(home + "/") else { return nil }
        let pieces = cwd.dropFirst(home.count + 1).split(separator: "/")
        guard let top = pieces.first, !top.hasPrefix("."), !excluded.contains(top.lowercased()) else { return nil }
        return marked(cwd, pieces) ?? (session ? .project(cwd) : nil)
    }

    private mutating func marked(_ cwd: String, _ pieces: [Substring]) -> Group? {
        let top = pieces[0]
        if let cached = cache[cwd] { return cached.path == nil ? nil : cached }
        var directory = home
        let inWorkspace = containers.contains(top.lowercased())
        for (index, piece) in pieces.enumerated() {
            if piece == "node_modules" || piece.hasPrefix(".") { break }
            directory += "/" + piece
            if index == 0 && inWorkspace { continue }
            if (index == 1 && inWorkspace) ||
                markers.contains(where: { FileManager.default.fileExists(atPath: directory + "/" + $0) }) {
                cache[cwd] = .project(directory)
                return .project(directory)
            }
        }
        cache[cwd] = .other
        return nil
    }
}

struct Reading: Sendable {
    let id: ProcessID
    let parent: Int32
    let name: String
    /// Changing it drops `traits`, which were read from the old path.
    var path = "" { didSet { traits = nil } }
    var directory = ""
    var bytes: UInt64 = 0
    /// The part of `bytes` that macOS has compressed. Nil when it could not be read.
    var compressed: UInt64?
    var cpu: Double?
    var ports: [UInt16] = []
    var stopped = false
    var project: Group?
    var chromeRole: ChromeRole?
    var chromeClient: Int32?
    var chromeService: String?
    var startSeconds: UInt64 = 0
    /// Everything read from the name and path, worked out once per process. Nil means work it out on demand.
    var traits: Traits?

    var isAgent: Bool { traits?.agent ?? computedAgent }
    var isDatabase: Bool { traits?.database ?? computedDatabase }
    var isTool: Bool { traits?.tool ?? computedTool }
    var inApp: Bool { traits?.inApp ?? path.contains(".app/") }
    var appBundle: String? { traits.map(\.bundle) ?? path.appBundle }

    static let toolNames: Set<String> = ["node", "npm", "pnpm", "yarn", "bun", "deno", "tsserver", "tsc", "ruby",
                                         "go", "java", "php", "cargo", "swift", "docker", "uv", "vite", "rustc"]

    func withTraits() -> Reading {
        guard traits == nil else { return self }
        var copy = self
        copy.traits = Traits(self)
        return copy
    }

    var computedAgent: Bool {
        let key = name.lowercased()
        return ["claude", "claude-code", "codex", "codex-cli", "gemini", "opencode", "aider", "cursor-agent"].contains(key)
            || key.hasPrefix("codex ") || key.hasPrefix("claude ")
            || path.contains("/.local/share/claude/versions/") || path.contains("/Codex.app/")
            || path.contains("/Claude.app/") || path.contains("/Codex Dev.app/")
    }

    var computedDatabase: Bool {
        ["postgres", "postmaster", "redis-server", "mysqld", "mongod", "mariadbd"].contains(name.lowercased())
    }

    var computedTool: Bool { computedAgent || computedDatabase || namedTool }

    /// A developer tool by name alone, leaving agents and databases aside.
    var namedTool: Bool {
        let key = name.lowercased()
        return key.hasPrefix("python") || key.hasPrefix("next-server") || Reading.toolNames.contains(key)
    }

    var title: String {
        if path.contains("/.local/share/claude/versions/") { return "Claude Code" }
        switch name.lowercased() {
        case "node": return "Node.js"
        case "postgres", "postmaster": return "PostgreSQL"
        case "redis-server": return "Redis"
        case "tsserver", "tsc": return "TypeScript"
        case "codex", "codex-cli": return "Codex"
        case "claude", "claude-code": return "Claude"
        case "python", "python3": return "Python"
        case "mysqld": return "MySQL"
        case "mongod": return "MongoDB"
        case let key where key.hasPrefix("next-server"): return "Next.js"
        default: return name
        }
    }
}

/// What a process is, from its name and path alone. These never change while the process runs the same program.
struct Traits: Sendable {
    let name: String
    let path: String
    let agent, database, tool, inApp, chromeBrowser, chromeHelper: Bool
    let bundle: String?
    let role: ResourceCategory?

    init(_ reading: Reading) {
        var plain = reading
        plain.traits = nil
        name = plain.name
        path = plain.path
        agent = plain.computedAgent
        database = plain.computedDatabase
        tool = agent || database || plain.namedTool
        bundle = path.appBundle
        // These need ".app/" or ".app.bundle/" in the path, which appBundle has already looked for.
        inApp = bundle != nil && path.contains(".app/")
        chromeHelper = bundle != nil && plain.chromeHelper
        chromeBrowser = path.isChromeBrowser
        role = plain.resourceRole(agent: agent, tool: tool)
    }

    func fits(_ name: String, _ path: String) -> Bool { self.name == name && self.path == path }

    /// The traits kept from an earlier sample, unless the process has since run another program under the same
    /// pid and start time, as `exec` does.
    static func reuse(_ kept: Traits?, for reading: Reading) -> Traits {
        if let kept, kept.fits(reading.name, reading.path) { return kept }
        return Traits(reading)
    }
}

struct ProcessForest {
    let records: [Int32: Reading]

    /// Readings that come without traits, as from tests and other callers, get them here.
    init(records: [Int32: Reading]) {
        self.records = records.values.allSatisfy { $0.traits != nil } ? records : records.mapValues { $0.withTraits() }
    }

    /// Keeps the readings as they come, so each check is worked out on every call. Tests compare against it.
    init(uncached records: [Int32: Reading]) { self.records = records }

    private func ancestry(of reading: Reading) -> [Reading] {
        var chain = [reading]
        var visited: Set<Int32> = [reading.id.pid]
        while let child = chain.last, let parent = records[child.parent],
              parent.id.start <= child.id.start, visited.insert(parent.id.pid).inserted {
            chain.append(parent)
        }
        return chain
    }

    typealias Owners = (owners: [Int32: Group], protected: Set<Int32>)

    /// The group each process is listed under, and the processes with an agent above them.
    func groups() -> Owners {
        var owners = [Int32: Group]()
        var protected = Set<Int32>()
        let bundles = records.compactMapValues(\.appBundle)
        // An app's helpers, and the tools it starts itself, go where the app goes: only the topmost process
        // of a bundle says what it is. A shell in between ends that, as in a terminal.
        func tooling(_ chain: [Reading]) -> Bool {
            var owned = false
            var seen = Set<String>()
            for reading in chain.reversed() {
                if let bundle = bundles[reading.id.pid] {
                    owned = true
                    if seen.insert(bundle).inserted, reading.isTool { return true }
                } else if !reading.isTool {
                    owned = false
                } else if !owned {
                    return true
                }
            }
            return false
        }
        for reading in records.values {
            let chain = ancestry(of: reading)
            if chain.contains(where: \.isAgent) { protected.insert(reading.id.pid) }
            let group: Group
            if let project = chain.compactMap(\.project).first {
                group = project
            } else if tooling(chain) {
                group = .tools
            } else if chain.contains(where: { $0.inApp || ($0.traits?.chromeBrowser ?? $0.path.isChromeBrowser) }) {
                group = .apps
            } else {
                group = .other
            }
            owners[reading.id.pid] = group
        }
        return (owners, protected)
    }

    func projects(_ known: Owners? = nil) -> [Project] {
        let (owners, protected) = known ?? groups()
        var children = [Int32: [Reading]]()
        var roots = [Group: [Reading]]()
        for reading in records.values {
            guard let owner = owners[reading.id.pid] else { continue }
            // A parent may have exited between samples. Never attach to a recycled PID.
            if let parent = records[reading.parent], owners[reading.parent] == owner,
               parent.id.start < reading.id.start {
                children[reading.parent, default: []].append(reading)
            } else {
                roots[owner, default: []].append(reading)
            }
        }

        func node(_ reading: Reading) -> ProcessNode {
            let descendants = (children[reading.id.pid] ?? []).sorted(by: { $0.id.start < $1.id.start }).map(node)
            let total = descendants.reduce(reading.bytes) { $0 + $1.bytes }
            let compressed = reading.compressed.map { own in descendants.reduce(own) { $0 + ($1.compressed ?? 0) } }
            let cpu = reading.cpu.map { initial in descendants.reduce(initial) { $0 + ($1.cpu ?? 0) } }
            let ports = Set(reading.ports + descendants.flatMap(\.ports)).sorted()
            let protection: Protection?
            if protected.contains(reading.id.pid) || descendants.contains(where: { $0.protection == .agent }) {
                protection = .agent
            } else if (reading.isDatabase && reading.project == nil) || descendants.contains(where: { $0.protection == .uncertain }) {
                protection = .uncertain
            } else {
                protection = nil
            }
            let detail: String
            if reading.stopped { detail = "Suspended" }
            else if let first = ports.first { detail = "Port \(first)" + (ports.count > 1 ? " +\(ports.count - 1)" : "") }
            else if reading.isAgent { detail = "Protected agent" }
            else if protection == .agent { detail = "Agent related" }
            else if protection == .uncertain { detail = "Ownership unclear" }
            else if !descendants.isEmpty { detail = "\(descendants.count) " + (descendants.count == 1 ? "child" : "children") }
            else { detail = "PID \(reading.id.pid)" }

            return ProcessNode(id: reading.id, name: reading.chromeService ?? reading.chromeRole?.label ?? reading.title, path: reading.path, directory: reading.directory,
                               bytes: total, cpu: cpu, ports: ports, activity: detail, protection: protection, children: descendants, chromeRole: reading.chromeRole,
                               chromeClient: reading.chromeClient, parent: reading.parent, started: reading.startSeconds, compressed: compressed)
        }

        return roots.map { group, readings in
            Project(group, readings.map(node).sorted {
                $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes
            })
        }.sorted { a, b in
            if (a.id.path != nil) != (b.id.path != nil) { return a.id.path != nil }
            if a.bytes == b.bytes { return a.id.subtitle < b.id.subtitle }
            return a.bytes > b.bytes
        }
    }
}
