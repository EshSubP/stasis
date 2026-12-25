import Foundation
import Testing
@testable import ProcessKit

/// What the shelf pays each time it lists a browser's windows: one TabMemory, then the bytes of every window.
/// Synthetic accounts only. Run with STASIS_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter TabMemoryBench
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["STASIS_BENCH"] != nil))
struct TabMemoryBench {
    static func account(profiles: Int, tabs: Int, windows: Int, loaded: Double) throws -> (ProcessNode, [TabReport]) {
        var reports = [TabReport]()
        var tabID = 1, client = 1
        var nodes = [ProcessNode]()
        for profile in 0..<profiles {
            var rows = [[String: Any]]()
            for i in 0..<(tabs / profiles) {
                var procs = [[String: Any]]()
                let isLoaded = Double(i % 100) / 100 < loaded
                if isLoaded {
                    procs.append(["id": client, "kind": "main", "hosts": [String]()]); client += 1
                    if i % 3 == 0 { procs.append(["id": client, "kind": "frame", "hosts": ["ads.example.com"]]); client += 1 }
                }
                rows.append(["id": tabID, "window": 1000 * profile + i % (windows / profiles), "index": i,
                             "title": "Page \(i)", "host": "site\(i % 150).example.com", "active": i % 40 == 0,
                             "pinned": false, "audible": false, "discarded": !isLoaded, "frozen": false,
                             "lastAccessed": 1.7e12 + Double(i), "procs": procs])
                tabID += 1
            }
            let body: [String: Any] = ["session": "s\(profile)", "version": 6, "tabs": rows, "resting": [[String: Any]]()]
            reports.append(try JSONDecoder().decode(TabReport.self, from: JSONSerialization.data(withJSONObject: body)))
        }
        for id in 1..<client {
            nodes.append(ProcessNode(id: ProcessID(Int32(50_000 + id), 1), name: "Renderer", bytes: UInt64(50 + id % 300) << 20,
                                     cpu: 0.1, activity: "", chromeRole: .renderer, chromeClient: Int32(id)))
        }
        let total = nodes.reduce(UInt64(1) << 30) { $0 + $1.bytes }
        return (ProcessNode(id: ProcessID(1, 1), name: "Google Chrome", bytes: total, cpu: 5, activity: "", children: nodes), reports)
    }

    /// Median milliseconds of one Spot.all-shaped pass over `runs` runs.
    static func median(_ browser: ProcessNode, _ reports: [TabReport], runs: Int = 15) -> Double {
        var times = [Double]()
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            let memory = TabMemory(browser: browser, reports: reports)
            var sum: UInt64 = 0
            for window in memory.windows where !memory.resting.contains(window.chromeID) { sum &+= memory.bytes(in: window) }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            precondition(sum > 0)
        }
        return times.sorted()[times.count / 2]
    }

    @Test(arguments: [(3, 963, 6), (4, 2_000, 40), (4, 2_000, 200), (4, 8_000, 400)])
    func listWindows(_ shape: (Int, Int, Int)) throws {
        let (browser, reports) = try Self.account(profiles: shape.0, tabs: shape.1, windows: shape.2, loaded: 0.3)
        let ms = Self.median(browser, reports)
        print(String(format: "TabMemoryBench %d tabs / %d profiles / %d windows: %.2f ms per pass (median of 15)",
                     shape.1, shape.0, shape.2, ms))
    }
}
