import Foundation
import MacProbe

extension STCPUTicks {
    // Mach exposes wrapping 32-bit counters summed over all cores.
    func utilization(since previous: STCPUTicks?) -> Double? {
        guard let previous else { return nil }
        let busy = UInt64(user &- previous.user) + UInt64(system &- previous.system)
            + UInt64(nice &- previous.nice)
        let total = busy + UInt64(idle &- previous.idle)
        return total == 0 ? nil : 100 * Double(busy) / Double(total)
    }
}

package enum ResourceCategory: String, Sendable, CaseIterable {
    case browsers = "Browsers"
    case agents = "AI agents"
    case development = "Development"
    case applications = "Applications"
    case other = "Other"
}

package struct ResourceUsage: Sendable, Identifiable {
    package let id: ResourceCategory
    package var count = 0
    package var bytes: UInt64 = 0
    /// The part of `bytes` that macOS has compressed. Nil when no process in the category could be measured.
    package var compressed: UInt64?
    package var cpu: Double?

    package init(id: ResourceCategory, count: Int = 0, bytes: UInt64 = 0, compressed: UInt64? = nil, cpu: Double? = nil) {
        self.id = id
        self.count = count
        self.bytes = bytes
        self.compressed = compressed
        self.cpu = cpu
    }

    /// What sits in memory as it is.
    package var resident: UInt64 { bytes - min(bytes, compressed ?? 0) }
}

/// The compressed store of the whole Mac. macOS packs memory that is not in use into it, and moves the oldest
/// of it to swap.
package struct Compressor: Sendable, Equatable {
    /// The RAM the store takes.
    package let occupied: UInt64
    /// What it holds, counted before compression. Part of it is in swap.
    package let holds: UInt64
    package init(occupied: UInt64, holds: UInt64) {
        self.occupied = occupied
        self.holds = holds
    }
}

/// How the memory in use divides, so the parts add up to the total macOS reports.
package struct MemoryAccount: Sendable, Equatable {
    /// Held by the user's processes, all of it.
    package let footprint: UInt64
    /// The part of the footprint that sits in memory as it is.
    package let resident: UInt64
    /// The part of the footprint that macOS has compressed.
    package let compressed: UInt64
    /// The RAM the compressed store takes.
    package let store: UInt64
    /// The rest of the memory in use: macOS itself and other accounts.
    package let system: UInt64
    /// Installed memory that is not in use.
    package let available: UInt64
    package let used: UInt64
    package let total: UInt64
    package let swap: UInt64?
}

extension Reading {
    private static let browserBundles = [
        "/Google Chrome.app/", "/Google Chrome.app.bundle/", "/Google Chrome Canary.app/",
        "/Chromium.app/", "/Safari.app/", "/Safari Technology Preview.app/",
        "/Firefox.app/", "/Arc.app/", "/Brave Browser.app/", "/Microsoft Edge.app/",
        "/Vivaldi.app/", "/Opera.app/", "/Zen.app/"
    ]

    var resourceRole: ResourceCategory? { traits.map(\.role) ?? computedResourceRole }

    var computedResourceRole: ResourceCategory? {
        resourceRole(agent: computedAgent, tool: computedTool)
    }

    func resourceRole(agent: Bool, tool: Bool) -> ResourceCategory? {
        if path.contains(".app"), Self.browserBundles.contains(where: path.contains) { return .browsers }
        if agent { return .agents }
        if tool { return .development }
        if path.contains(".app/") || path.contains(".app.bundle/") { return .applications }
        return nil
    }
}

extension ProcessForest {
    /// Each category counts what its screen lists, so a figure here matches the list it opens. Applications and
    /// Browsers together are the Applications group, Other is Other processes, and AI agents and Development
    /// split the projects and Dev tools by what kind of software a process is or descends from.
    func breakdown(_ known: [Int32: Group]? = nil) -> [ResourceUsage] {
        // Use individual footprints, never the child-inclusive process rows.
        let roles = records.compactMapValues(\.resourceRole)
        let owners = known ?? groups().owners
        var totals = [ResourceCategory: ResourceUsage]()
        for reading in records.values {
            var current = reading
            var kind: ResourceCategory?
            while true {
                if let role = roles[current.id.pid] { kind = role; break }
                if current.project != nil { kind = .development; break }
                guard let parent = records[current.parent], parent.id.start < current.id.start else { break }
                current = parent
            }
            let category: ResourceCategory = switch owners[reading.id.pid] ?? .other {
            case .apps: kind == .browsers ? .browsers : .applications
            case .other: .other
            case .tools, .project: kind == .agents ? .agents : .development
            }
            var row = totals[category] ?? ResourceUsage(id: category)
            row.count += 1
            row.bytes += reading.bytes
            if let compressed = reading.compressed { row.compressed = (row.compressed ?? 0) + min(compressed, reading.bytes) }
            if let cpu = reading.cpu { row.cpu = (row.cpu ?? 0) + cpu }
            totals[category] = row
        }
        return ResourceCategory.allCases.map { totals[$0] ?? ResourceUsage(id: $0) }
    }
}

extension Snapshot {
    package var usedPercent: Int? {
        guard let used, total > 0 else { return nil }
        return min(100, Int((Double(used) * 100 / Double(total)).rounded()))
    }

    /// Nil when macOS did not say how much is compressed, as then the parts cannot be told apart.
    package var account: MemoryAccount? {
        guard let used, let compressor, resources.contains(where: { $0.compressed != nil }) else { return nil }
        let footprint = resources.reduce(0) { $0 + $1.bytes }
        let resident = resources.reduce(0) { $0 + $1.resident }
        // Footprints can count shared memory twice, so the parts are fitted inside the total in this order.
        let store = min(compressor.occupied, used)
        let mine = min(resident, used - store)
        return MemoryAccount(footprint: footprint, resident: mine, compressed: footprint - min(footprint, resident),
                             store: store, system: used - store - mine, available: total - min(total, used),
                             used: used, total: total, swap: swapUsed)
    }

    package var topProjects: [Project] {
        Array(projects.lazy.filter { $0.id.path != nil }.prefix(3))
    }
}
