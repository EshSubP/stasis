import Testing
import Foundation
import MacProbe
@testable import ProcessKit

// Measures agent discovery with synthetic Claude Code sessions: live processes named claude, each with a
// session file, beside thousands of files left by sessions that ended. Skipped unless STASIS_BENCH is set:
//   STASIS_BENCH=1 STASIS_BENCH_AGENTS=50 swift test -c release --filter agentDiscoveryBenchmark
// Wrap in `taskpolicy -c background` to run on the efficiency cores, as a slow Mac would.
@Test(.enabled(if: ProcessInfo.processInfo.environment["STASIS_BENCH"] != nil))
func agentDiscoveryBenchmark() throws {
    let env = ProcessInfo.processInfo.environment
    let agents = Int(env["STASIS_BENCH_AGENTS"] ?? "") ?? 50
    let ended = Int(env["STASIS_BENCH_FILES"] ?? "") ?? 2000
    let ticks = Int(env["STASIS_BENCH_TICKS"] ?? "") ?? 20
    let files = FileManager.default
    let base = files.temporaryDirectory.appendingPathComponent("stasis-bench-" + UUID().uuidString)
    let folder = base.appendingPathComponent("claude")
    let bin = base.appendingPathComponent("bin/claude")
    try files.createDirectory(at: folder.appendingPathComponent("sessions"), withIntermediateDirectories: true)
    try files.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.copyItem(atPath: "/bin/sleep", toPath: bin.path)
    // A copied system binary loses its signature, and macOS kills it on launch. Sign the copy.
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["-s", "-", "-f", bin.path]
    sign.standardError = FileHandle.nullDevice
    try sign.run()
    sign.waitUntilExit()
    var children = [Process]()
    defer {
        for child in children { child.terminate() }
        try? files.removeItem(at: base)
    }
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.timeZone = TimeZone(secondsFromGMT: 0)
    stamp.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    func write(_ pid: Int32, start: UInt64, id: UUID = UUID()) throws {
        let json = """
        {"pid":\(pid),"sessionId":"\(id.uuidString)","cwd":"/Users/x/Dev/p\(pid)","name":"session \(pid)",\
        "status":"idle","statusUpdatedAt":1766620800000,\
        "procStart":"\(stamp.string(from: Date(timeIntervalSince1970: TimeInterval(start))))"}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("sessions/\(pid).json"))
    }
    for _ in 0..<agents {
        let child = Process()
        child.executableURL = bin
        child.arguments = ["600"]
        child.environment = ["CLAUDE_CONFIG_DIR": folder.path, "PATH": "/usr/bin:/bin", "HOME": base.path,
                             "TERM": "xterm-256color", "LANG": "en_US.UTF-8",
                             // A terminal session's environment runs to a few kilobytes.
                             "PADDING": String(repeating: "x", count: 3000)]
        try child.run()
        children.append(child)
        var info = STProcess()
        #expect(st_read_process(child.processIdentifier, &info))
        try write(child.processIdentifier, start: info.start_seconds)
    }
    // Files whose processes ended long ago: numbers far above any live PID.
    for n in 0..<ended { try write(Int32(200_000 + n), start: 1_700_000_000) }

    func records() -> [Int32: Reading] {
        var pids = [pid_t](repeating: 0, count: max(512, Int(st_user_pids(nil, 0)) + 128))
        let count = pids.withUnsafeMutableBufferPointer { st_user_pids($0.baseAddress, Int32($0.count)) }
        var result = [Int32: Reading]()
        var info = STProcess()
        for pid in pids.prefix(Int(count)) where st_read_process(pid, &info) {
            let path = withUnsafeBytes(of: &info.executable) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let name = withUnsafeBytes(of: &info.name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            var reading = Reading(id: .init(pid, info.start), parent: info.parent, name: name, path: path, bytes: info.footprint)
            reading.startSeconds = info.start_seconds
            result[pid] = reading
        }
        return result
    }
    let snapshot = records()
    let home = NSHomeDirectory()
    func clock(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
    var found = 0
    var first = 0.0
    var times = [Double]()
    for tick in 0...ticks {
        let ms = clock { found = AgentIndex.discover(snapshot, home: home).filter { $0.claude?.folder == folder.path }.count }
        if tick == 0 { first = ms } else { times.append(ms) }
    }
    times.sort()
    #expect(found == agents)
    let probe = Array(snapshot.values.filter { $0.path.hasSuffix(bin.path) }.prefix(5))
    var traces = [Double]()
    for record in probe {
        let id = AgentIndex.discover([record.id.pid: record], home: home).first?.id.thread
        traces.append(clock { #expect(AgentProbe.trace(id!, home: home, folder: folder.path)?.pid == record.id.pid) })
    }
    traces.sort()
    print(String(format: "BENCH agents=%d files=%d processes=%d discover first %.2f ms, then median %.2f ms (min %.2f, max %.2f) over %d ticks; trace median %.2f ms",
                 agents, ended, snapshot.count, first, times[times.count / 2], times[0], times[times.count - 1], ticks,
                 traces.isEmpty ? 0 : traces[traces.count / 2]))
}
