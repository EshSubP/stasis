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
    package var cpu: Double?
}

extension Reading {
    private static let browserBundles = [
        "/Google Chrome.app/", "/Google Chrome.app.bundle/", "/Google Chrome Canary.app/",
        "/Chromium.app/", "/Safari.app/", "/Safari Technology Preview.app/",
        "/Firefox.app/", "/Arc.app/", "/Brave Browser.app/", "/Microsoft Edge.app/",
        "/Vivaldi.app/", "/Opera.app/", "/Zen.app/"
    ]

    var resourceRole: ResourceCategory? {
        if path.contains(".app"), Self.browserBundles.contains(where: path.contains) { return .browsers }
        if isAgent { return .agents }
        if isTool { return .development }
        if path.contains(".app/") || path.contains(".app.bundle/") { return .applications }
        return nil
    }
}

extension ProcessForest {
    func breakdown() -> [ResourceUsage] {
        // Use individual footprints, never the child-inclusive process rows.
        let roles = records.compactMapValues(\.resourceRole)
        var totals = [ResourceCategory: ResourceUsage]()
        for reading in records.values {
            var current = reading
            var category: ResourceCategory = .other
            while true {
                if let role = roles[current.id.pid] { category = role; break }
                if current.project != nil { category = .development; break }
                guard let parent = records[current.parent], parent.id.start < current.id.start else { break }
                current = parent
            }
            var row = totals[category] ?? ResourceUsage(id: category)
            row.count += 1
            row.bytes += reading.bytes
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

    package var topProjects: [Project] {
        Array(projects.lazy.filter { $0.id.path != nil }.prefix(3))
    }
}
