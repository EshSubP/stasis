import Foundation

package struct ProcessID: Hashable, Sendable {
    package let pid: Int32
    package let start: UInt64

    package init(_ pid: Int32, _ start: UInt64) {
        self.pid = pid
        self.start = start
    }
}

package enum Pressure: Int32, Sendable {
    case unknown = 0, normal = 1, elevated = 2, critical = 4
}

package enum Group: Hashable, Sendable {
    case project(String)
    case tools, apps, other

    package var path: String? {
        if case let .project(path) = self { return path }
        return nil
    }

    package var name: String {
        switch self {
        case .project(let path):
            let folder = (path as NSString).lastPathComponent
            return folder.prefix(1).uppercased() + folder.dropFirst()
        case .tools: return "Dev tools"
        case .apps: return "Applications"
        case .other: return "Other processes"
        }
    }

    package var subtitle: String {
        switch self {
        case .project(let path): return (path as NSString).abbreviatingWithTildeInPath
        case .tools: return "Tools without a known project"
        case .apps: return "Apps and their helpers"
        case .other: return "Other processes owned by you"
        }
    }
}

package enum Protection: Sendable {
    case agent, shared, uncertain
}

package struct ProcessNode: Identifiable, Sendable {
    package let id: ProcessID
    package let name: String
    package let path: String
    package let directory: String
    package let bytes: UInt64
    /// The part of `bytes` that macOS has compressed, in RAM or in swap. Nil when it could not be read.
    package let compressed: UInt64?
    package let cpu: Double?
    package let ports: [UInt16]
    package let activity: String
    package let protection: Protection?
    package let chromeRole: ChromeRole?
    /// Chrome's own ID for a renderer, unique within one browser process.
    package let chromeClient: Int32?
    /// The process that started it. 1 is launchd: a job of its own, or something whose starter has exited.
    package let parent: Int32
    /// Seconds since 1970. Zero when unknown.
    package let started: UInt64
    /// What it hangs from. Read for the top of each row, and only when a list is being shown.
    package var origin: Origin?
    package let children: [ProcessNode]

    package init(id: ProcessID, name: String, path: String = "", directory: String = "",
                 bytes: UInt64, cpu: Double?, ports: [UInt16] = [], activity: String,
                 protection: Protection? = nil, children: [ProcessNode] = [], chromeRole: ChromeRole? = nil,
                 chromeClient: Int32? = nil, parent: Int32 = 0, started: UInt64 = 0, compressed: UInt64? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.directory = directory
        self.bytes = bytes
        self.compressed = compressed
        self.cpu = cpu
        self.ports = ports
        self.activity = activity
        self.protection = protection
        self.children = children
        self.chromeRole = chromeRole
        self.chromeClient = chromeClient
        self.parent = parent
        self.started = started
    }

    package func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || chromeRole?.rawValue.localizedCaseInsensitiveContains(query) == true
            || activity.localizedCaseInsensitiveContains(query)
            || String(id.pid).contains(query)
            || ports.contains { String($0).contains(query) }
            || children.contains { $0.matches(query) }
    }
}

package struct Project: Identifiable, Sendable {
    package let id: Group
    package let processes: [ProcessNode]
    package let bytes: UInt64
    package init(_ id: Group, _ processes: [ProcessNode]) {
        self.id = id
        self.processes = processes
        self.bytes = processes.reduce(0) { $0 + $1.bytes }
    }

    package func availableSelection(_ selection: Set<ProcessID>) -> Set<ProcessID> {
        selection.intersection(processes.filter { $0.protection == nil }.map(\.id))
    }
}

package struct Snapshot: Sendable {
    package var recorded: Int64?
    package var historyFailed = false
    package var rising: [ProcessGrowth] = []
    package let systemCPU: Double?
    package let swapUsed: UInt64?
    package let compressor: Compressor?
    package let resources: [ResourceUsage]
    package let sessions: [AgentSession]
    package let projects: [Project]
    package let pressure: Pressure
    package let used: UInt64?
    package let total: UInt64

    package init(projects: [Project], pressure: Pressure, used: UInt64?, total: UInt64, sessions: [AgentSession] = [],
                 systemCPU: Double? = nil, swapUsed: UInt64? = nil, resources: [ResourceUsage] = [],
                 compressor: Compressor? = nil) {
        self.systemCPU = systemCPU
        self.swapUsed = swapUsed
        self.compressor = compressor
        self.resources = resources
        self.sessions = sessions
        self.projects = projects
        self.pressure = pressure
        self.used = used
        self.total = total
    }
}
