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
    package init() {}

    package func scoutHistory(for id: ProcessID) -> [ScoutPoint] {
        growth.readings(for: id)
    }

    package func series(scope: HistoryScope, selection: Int64?, seconds: Int64) throws -> HistorySeries {
        guard let store else { throw HistoryStore.Failure.sqlite(1) }
        return try store.series(scope: scope, selection: selection, seconds: seconds,
                                now: Int64(Date.now.timeIntervalSince1970))
    }

    package func sample(includeAgents: Bool = false, recordHistory: Bool = false) -> Snapshot {
        var locator = ProjectLocator(home: NSHomeDirectory())
        var next: [ProcessID: Counter] = [:]
        var nextRoles: [ProcessID: ChromeIdentity] = [:]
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
            if reading.chromeHelper {
                let fallback: ChromeRole = path.contains("Renderer") ? .renderer : .other
                let identity = roles[id] ?? ChromeRole.read(pid, fallback: fallback)
                reading.chromeRole = identity.role
                reading.chromeClient = identity.client
                reading.chromeService = identity.service
                nextRoles[id] = identity
            }
            if (!path.contains(".app/") && !path.isChromeBrowser) || reading.isTool {
                reading.project = locator.project(at: directory)
            }
            if reading.project != nil || reading.isTool {
                let n = ports.withUnsafeMutableBufferPointer { st_listeners(pid, $0.baseAddress, Int32($0.count)) }
                reading.ports = Array(ports.prefix(Int(n)))
            }
            records[pid] = reading
        }
        roles = nextRoles
        counters = next
        let used = st_used_memory()
        var ticks = STCPUTicks()
        let currentCPU = st_cpu_ticks(&ticks) ? ticks : nil
        let utilization = currentCPU?.utilization(since: previousCPU)
        previousCPU = currentCPU
        var swap: UInt64 = 0
        let swapUsed = st_swap_used(&swap) ? swap : nil
        let forest = ProcessForest(records: records)
        let now = Int64(Date.now.timeIntervalSince1970)
        let due = recordHistory && (lastRecord.map { now < $0 || now - $0 >= 15 } ?? true)
        var snapshot = Snapshot(projects: forest.projects(),
                        pressure: Pressure(rawValue: st_pressure()) ?? .unknown,
                        used: used > 0 ? used : nil, total: ProcessInfo.processInfo.physicalMemory,
                        sessions: (includeAgents || due) ? AgentIndex.discover(records, home: NSHomeDirectory()) : [],
                        systemCPU: utilization, swapUsed: swapUsed, resources: forest.breakdown())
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
