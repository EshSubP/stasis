import Darwin
import MacProbe

/// The only place Stasis signals another process.
package enum Reclaim {
    /// Stasis and what it was launched from. These are never signalled.
    package static let own: Set<Int32> = {
        var chain: Set<Int32> = [getpid()]
        var pid = getpid()
        while let up = parent(of: pid), up > 1, chain.insert(up).inserted { pid = up }
        return chain
    }()

    /// A terminal reaches its shell through login, which runs as root, so this reads any process.
    private static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    package static func identity(of pid: Int32) -> ProcessID? {
        var info = STProcess()
        return st_read_process(pid, &info) ? ProcessID(pid, info.start) : nil
    }

    /// Signals only while the PID still names the process that was sampled, and only one of the user's own.
    @discardableResult
    package static func end(_ id: ProcessID, force: Bool = false) -> Bool {
        guard id.pid > 1, !own.contains(id.pid), identity(of: id.pid) == id else { return false }
        return kill(id.pid, force ? SIGKILL : SIGTERM) == 0
    }

    /// The root goes first, so a supervisor does not restart the children it loses.
    @discardableResult
    package static func end(tree node: ProcessNode, force: Bool = false) -> Int {
        let members = node.flattened
        guard !members.contains(where: { own.contains($0.id.pid) }) else { return 0 }
        return members.reduce(0) { $0 + (end($1.id, force: force) ? 1 : 0) }
    }
}
