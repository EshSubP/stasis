import Foundation
import CryptoKit

package enum HistoryScope: String, CaseIterable, Sendable {
    case system = "System", project = "Projects", session = "Agents"
}

package struct HistorySubject: Identifiable, Hashable, Sendable {
    package let id: Int64
    package let name: String
}

package struct HistoryPoint: Identifiable, Sendable {
    package let id: Int64
    package var time: Date { Date(timeIntervalSince1970: Double(id)) }
    package let memory: Double?
    package let cpu: Double?
    package let pressure: Double?
    package let swap: Double?
    package let traffic: Double?
}

package struct HistorySeries: Sendable {
    package let subjects: [HistorySubject]
    package let selected: HistorySubject?
    package let points: [HistoryPoint]
}

struct HistorySample {
    let scope: HistoryScope
    let key: String
    let name: String
    let memory: UInt64?
    let cpu: Double?
    var pressure: Int32?
    var swap: UInt64?
    var traffic: Double?

    static func collect(_ snapshot: Snapshot, traffic: Double?) -> [Self] {
        func hash(_ value: String) -> String {
            Data(SHA256.hash(data: Data(value.utf8)).prefix(16)).base64EncodedString()
        }
        var rows = [Self(scope: .system, key: "mac", name: "This Mac", memory: snapshot.used,
                         cpu: snapshot.systemCPU,
                         pressure: snapshot.pressure == .unknown ? nil : snapshot.pressure.rawValue,
                         swap: snapshot.swapUsed, traffic: traffic)]
        for project in snapshot.projects {
            guard let path = project.id.path else { continue }
            let values = project.processes.compactMap(\.cpu)
            rows.append(Self(scope: .project, key: hash(path), name: project.id.name, memory: project.bytes,
                             cpu: values.isEmpty ? nil : values.reduce(0, +)))
        }
        for session in snapshot.sessions where !session.shared {
            let pid = session.id.process
            let suffix = session.id.thread == nil ? session.identifier : String(session.identifier.suffix(10))
            let project = (session.project as NSString).lastPathComponent
            let label = [project, session.agent, suffix].filter { !$0.isEmpty }.joined(separator: " · ")
            let identity = "\(session.agent)|\(pid.pid)|\(pid.start)|\(session.identifier)"
            rows.append(Self(scope: .session, key: hash(identity), name: label,
                             memory: session.members.isEmpty ? nil : session.bytes, cpu: session.cpu))
        }
        return rows
    }
}

package struct ProcessGrowth: Identifiable, Sendable {
    package let id: ProcessID
    package let name: String
    package let bytes: UInt64
    package let seconds: Int64
}

struct GrowthTracker {
    private var recent: [ProcessID: [(time: Int64, bytes: UInt64)]] = [:]

    func readings(for id: ProcessID) -> [ScoutPoint] {
        (recent[id] ?? []).map { ScoutPoint(time: $0.time, bytes: $0.bytes) }
    }

    // Keep only live PIDs and individual footprints, not process-tree totals.
    mutating func update(_ records: [Int32: Reading], at time: Int64) -> [ProcessGrowth] {
        var next: [ProcessID: [(time: Int64, bytes: UInt64)]] = [:]
        var rising = [ProcessGrowth]()
        for process in records.values {
            var values = recent[process.id] ?? []
            if let last = values.last, time <= last.time || time - last.time > 45 { values.removeAll() }
            values.removeAll { $0.time < time - 900 }
            values.append((time, process.bytes))
            next[process.id] = values
            guard let first = values.first, time - first.time >= 60,
                  process.bytes > first.bytes, process.bytes - first.bytes >= 16 * 1_048_576 else { continue }
            let increases = zip(values, values.dropFirst()).filter { $0.bytes < $1.bytes }.count
            guard increases >= 3 else { continue }
            rising.append(ProcessGrowth(id: process.id, name: process.title,
                                        bytes: process.bytes - first.bytes, seconds: time - first.time))
        }
        recent = next
        return Array(rising.sorted { $0.bytes > $1.bytes }.prefix(5))
    }
}
