import Darwin
import Foundation
import MacProbe

struct Counter {
    let time: UInt64
    let cpu: UInt64

    func percent(since previous: Counter?) -> Double? {
        guard let previous, previous.time < time, previous.cpu <= cpu else { return nil }
        // Both counters use Mach absolute ticks. 100% represents one logical core.
        return 100 * Double(cpu - previous.cpu) / Double(time - previous.time)
    }
}

private func decode<T>(_ string: inout T) -> String {
    withUnsafeBytes(of: &string) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
}

package actor Monitor {
    private var previousCPU: STCPUTicks?
    private var counters: [ProcessID: Counter] = [:]
    private var roles: [ProcessID: ChromeIdentity] = [:]
    private var store: HistoryStore?
    private var lastRecord: Int64?
    private var previousTraffic: UInt64?
    private var growth = GrowthTracker()
    private var rising = [ProcessGrowth]()
    private var historyFailed = false
    /// The agent session each parentless process names in its environment, asked once. Nil inside is none.
    private var starters: [ProcessID: UUID?] = [:]
    /// The folder each of those sessions ran in, looked up once.
    private var folders: [UUID: String?] = [:]
    /// What each row hangs from, kept while its parent stays the same. Something left on its own is read again
    /// after a minute, because the session that started it can end.
    private var origins: [ProcessID: (parent: Int32, read: Int64, origin: Origin?)] = [:]
    /// What each process is, from its name and path, kept while it runs the same program.
    private var traits: [ProcessID: Traits] = [:]

    private func placed(_ projects: [Project], at now: Int64) -> [Project] {
        var next: [ProcessID: (parent: Int32, read: Int64, origin: Origin?)] = [:]
        let result = projects.map { project in
            Project(project.id, project.processes.map { row in
                var row = row
                if let known = origins[row.id], known.parent == row.parent, known.origin?.isLeft != true || now - known.read < 60 {
                    next[row.id] = known
                } else {
                    next[row.id] = (row.parent, now, ScoutOrigin.live(row))
                }
                row.origin = next[row.id]?.origin
                return row
            })
        }
        origins = next
        return result
    }
    /// Reads the session a process names, and the data folder to look it up in. macOS hides the environment of its own programs.
    private let starter: @Sendable (Int32) -> (session: UUID, data: String?)?
    package init() {
        starter = { pid in AgentProbe.session(pid).map { ($0, AgentProbe.claudeFolder(pid)) } }
    }
    init(starter: @escaping @Sendable (Int32) -> (session: UUID, data: String?)?) { self.starter = starter }

    /// The folder of the agent session that started this process, when its environment still names one.
    private func origin(of id: ProcessID, keeping next: inout [ProcessID: UUID?]) -> String? {
        if let asked = starters[id] {
            next[id] = asked
            return asked.flatMap { folders[$0] ?? nil }
        }
        let found = starter(id.pid)
        next[id] = .some(found?.session)
        guard let found else { return nil }
        if let known = folders[found.session] { return known }
        let folder = AgentProbe.trace(found.session, home: NSHomeDirectory(), folder: found.data)?.directory
        folders[found.session] = .some(folder)
        return folder
    }

    package func scoutHistory(for id: ProcessID) -> [ScoutPoint] {
        growth.readings(for: id)
    }

    package func series(scope: HistoryScope, selection: Int64?, seconds: Int64) throws -> HistorySeries {
        guard let store else { throw HistoryStore.Failure.sqlite(1) }
        return try store.series(scope: scope, selection: selection, seconds: seconds,
                                now: Int64(Date.now.timeIntervalSince1970))
    }

    /// `origins` reads what the top of each row hangs from, for the screens that list processes.
    package func sample(includeAgents: Bool = false, recordHistory: Bool = false, origins: Bool = false) -> Snapshot {
        var locator = ProjectLocator(home: NSHomeDirectory())
        var next: [ProcessID: Counter] = [:]
        var nextRoles: [ProcessID: ChromeIdentity] = [:]
        var nextStarters: [ProcessID: UUID?] = [:]
        var nextTraits: [ProcessID: Traits] = [:]
        nextTraits.reserveCapacity(traits.count)
        var records: [Int32: Reading] = [:]
        var pids = [pid_t](repeating: 0, count: max(512, Int(st_user_pids(nil, 0)) + 128))
        let count = pids.withUnsafeMutableBufferPointer { st_user_pids($0.baseAddress, Int32($0.count)) }
        var info = STProcess()
        var ports = [UInt16](repeating: 0, count: 16)
        for pid in pids.prefix(Int(count)) where st_read_process(pid, &info) {
            let id = ProcessID(pid, info.start)
            let current = Counter(time: mach_absolute_time(), cpu: info.cpu_ticks)
            next[id] = current
            let path = decode(&info.executable)
            let name = decode(&info.name)
            let directory = decode(&info.cwd)
            var reading = Reading(id: id, parent: info.parent,
                                  name: name.isEmpty ? "PID \(pid)" : name,
                                  path: path, directory: directory, bytes: info.footprint,
                                  cpu: current.percent(since: counters[id]), stopped: info.stopped)
            reading.startSeconds = info.start_seconds
            if info.measured { reading.compressed = info.compressed }
            let known = Traits.reuse(traits[id], for: reading)
            reading.traits = known
            nextTraits[id] = known
            if reading.chromeHelper {
                let fallback: ChromeRole = path.contains("Renderer") ? .renderer : .other
                let identity = roles[id] ?? ChromeRole.read(pid, fallback: fallback)
                reading.chromeRole = identity.role
                reading.chromeClient = identity.client
                reading.chromeService = identity.service
                nextRoles[id] = identity
            }
            if (!known.inApp && !known.chromeBrowser) || known.tool {
                reading.project = locator.project(at: directory, session: reading.isAgent)
            }
            // Something left on its own in a folder that says nothing, such as a scratchpad, belongs where the
            // agent session that started it ran. A tmux server is left alone, since unrelated work runs under it.
            if reading.project == nil, info.parent == 1, !["", "/"].contains(directory), !path.contains(".app/"), !name.hasPrefix("tmux"),
               let folder = origin(of: id, keeping: &nextStarters) {
                reading.project = locator.project(at: folder, session: true)
            }
            if reading.project != nil || reading.isTool {
                let n = ports.withUnsafeMutableBufferPointer { st_listeners(pid, $0.baseAddress, Int32($0.count)) }
                reading.ports = Array(ports.prefix(Int(n)))
            }
            records[pid] = reading
        }
        roles = nextRoles
        traits = nextTraits
        starters = nextStarters
        counters = next
        let used = st_used_memory()
        var ticks = STCPUTicks()
        let currentCPU = st_cpu_ticks(&ticks) ? ticks : nil
        let utilization = currentCPU?.utilization(since: previousCPU)
        previousCPU = currentCPU
        var swap: UInt64 = 0
        let swapUsed = st_swap_used(&swap) ? swap : nil
        var occupied: UInt64 = 0, holds: UInt64 = 0
        let compressor = st_compressor(&occupied, &holds) ? Compressor(occupied: occupied, holds: holds) : nil
        let forest = ProcessForest(records: records)
        let now = Int64(Date.now.timeIntervalSince1970)
        let due = recordHistory && (lastRecord.map { now < $0 || now - $0 >= 15 } ?? true)
        let owners = forest.groups()
        let projects = forest.projects(owners)
        var snapshot = Snapshot(projects: origins ? placed(projects, at: now) : projects,
                        pressure: Pressure(rawValue: st_pressure()) ?? .unknown,
                        used: used > 0 ? used : nil, total: ProcessInfo.processInfo.physicalMemory,
                        sessions: (includeAgents || due) ? AgentIndex.discover(records, home: NSHomeDirectory()) : [],
                        systemCPU: utilization, swapUsed: swapUsed, resources: forest.breakdown(owners.owners), compressor: compressor)
        if due {
            var bytes: UInt64 = 0
            let traffic = st_swap_traffic(&bytes) ? bytes : nil
            var rate: Double?
            if let previousTraffic, let traffic, let lastRecord, traffic >= previousTraffic,
               (1...45).contains(now - lastRecord) {
                rate = Double(traffic - previousTraffic) / Double(now - lastRecord)
            }
            previousTraffic = traffic
            lastRecord = now
            rising = growth.update(records, at: now)
            do {
                if store == nil { store = try HistoryStore() }
                try store?.append(HistorySample.collect(snapshot, traffic: rate), at: now)
                historyFailed = false
            } catch { historyFailed = true }
        }
        snapshot.recorded = lastRecord
        snapshot.historyFailed = historyFailed
        snapshot.rising = rising
        return snapshot
    }
}
