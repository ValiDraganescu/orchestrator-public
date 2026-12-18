import Darwin
import Foundation

/// Stops a PTY's whole process tree, not just the shell's process group.
///
/// A script with job control (`set -m`, as `dev.sh`-style launchers use
/// to stop their servers as a group) puts each background job in its own
/// process group, so `kill(-shellPid)` never reaches them. When the
/// launcher then dies before its own cleanup finishes, its servers are
/// orphaned to launchd: they keep the ports and the PTY, and Stop
/// "doesn't work". So the tree is read from the kernel (`KERN_PROC_ALL`)
/// BEFORE signalling, while the parent links still lead to the shell, and
/// every descendant and every process group they lead is signalled.
public enum ProcessTree {
    struct Entry: Equatable {
        let pid: pid_t
        let ppid: pid_t
        let pgid: pid_t
        var isZombie = false
    }

    /// SIGTERM the tree under `root` now, SIGKILL what is left of it after
    /// `grace`. The set is captured once, up front: by the time the chaser
    /// runs, orphans have been re-parented to launchd and no longer link
    /// back to `root`.
    public static func terminate(root: pid_t, grace: TimeInterval = 0.75) {
        guard root > 1 else { return }
        let targets = targets(root: root, table: snapshot(), ownGroup: getpgrp())
        send(SIGTERM, to: targets)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            send(SIGKILL, to: targets)
        }
    }

    /// The process groups and pids to signal for `root`'s tree: `root`'s
    /// own group (forkpty makes the shell its leader), every descendant,
    /// and the group each descendant is in. Never our own group or
    /// launchd's.
    static func targets(root: pid_t, table: [Entry], ownGroup: pid_t) -> (groups: [pid_t], pids: [pid_t]) {
        var children: [pid_t: [Entry]] = [:]
        for entry in table { children[entry.ppid, default: []].append(entry) }
        var pids: [pid_t] = []
        var groups: [pid_t] = [root]
        var queue = [root]
        var seen: Set<pid_t> = [root]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where seen.insert(child.pid).inserted {
                pids.append(child.pid)
                if !groups.contains(child.pgid) { groups.append(child.pgid) }
                queue.append(child.pid)
            }
        }
        groups.removeAll { $0 <= 1 || $0 == ownGroup }
        return (groups, pids)
    }

    /// Every live process in the trees under `roots`, the roots included.
    /// Read it BEFORE terminating them: orphans lose their parent link.
    public static func pids(under roots: [pid_t]) -> Set<pid_t> {
        let table = snapshot()
        return roots.filter { $0 > 1 }.reduce(into: Set<pid_t>()) { all, root in
            all.insert(root)
            all.formUnion(targets(root: root, table: table, ownGroup: getpgrp()).pids)
        }
    }

    /// Wait until every one of `pids` has exited (a zombie has), at most
    /// `timeout`: `terminate`'s SIGKILL lands after 0.75s. False when some
    /// are still running.
    @discardableResult
    public static func waitForExit(of pids: Set<pid_t>, timeout: TimeInterval = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while snapshot().contains(where: { !$0.isZombie && pids.contains($0.pid) }) {
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    private static func send(_ signal: Int32, to targets: (groups: [pid_t], pids: [pid_t])) {
        for group in targets.groups { _ = kill(-group, signal) }
        for pid in targets.pids { _ = kill(pid, signal) }
    }

    /// Every process's pid, parent and group.
    static func snapshot() -> [Entry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes started between the two calls.
        size += size / 8
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map {
            Entry(pid: $0.kp_proc.p_pid, ppid: $0.kp_eproc.e_ppid, pgid: $0.kp_eproc.e_pgid,
                  isZombie: Int32($0.kp_proc.p_stat) == SZOMB)
        }
    }
}
