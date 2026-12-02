import Darwin
import Foundation

/// Discovers TCP listen ports bound by a `RunSession`'s process tree.
///
/// Strategy: walk the ppid chain from the shell pid downward to collect
/// every descendant, then `lsof -a -p <csv> -nP -iTCP -sTCP:LISTEN -Fn`
/// across the lot. Framework-agnostic; works for vite/tsx/whatever the
/// user picks.
///
/// **Why descendants by ppid, not by pgid:** interactive shells (zsh
/// with job control on, which is the default) put each foreground
/// command pipeline into its own process group so they can be
/// signalled independently. So `bash scripts/dev.sh` running under a
/// zsh shell ends up in pgid=bash's pid, not in the shell's pgid —
/// the shell's pgid only contains the shell itself. Walking ppid
/// captures the whole tree regardless of where job-control rearranged
/// the pgids.
public enum PortDetector {
    /// Discover listening TCP ports anywhere in the descendant tree of
    /// `shellPid` (inclusive). Returns sorted, deduplicated integers.
    /// Never throws — on any subprocess failure (lsof missing, ps quirk,
    /// race with process exit) returns `[]`. The poller calling this is
    /// allowed to keep returning the previous snapshot until a
    /// successful read happens.
    public static func discover(shellPid: Int32) -> [Int] {
        guard shellPid > 0 else { return [] }
        let pids = descendants(of: shellPid)
        guard !pids.isEmpty else { return [] }
        return listenPorts(forPids: pids)
    }

    /// Enumerate `rootPid` plus every descendant by walking the ppid map.
    /// O(N) over the system's process list — `ps` is called once.
    private static func descendants(of rootPid: Int32) -> [Int32] {
        // `ps -axo pid=,ppid=` produces lines like:
        //   12345 67890
        // The trailing `=` suppresses the header.
        guard let raw = runCapturing("/bin/ps", ["-axo", "pid=,ppid="]) else {
            return []
        }
        // Build child-of-parent map.
        var children: [Int32: [Int32]] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1])
            else { continue }
            children[ppid, default: []].append(pid)
        }
        // BFS from rootPid.
        var out: [Int32] = [rootPid]
        var queue: [Int32] = [rootPid]
        while let pid = queue.first {
            queue.removeFirst()
            if let kids = children[pid] {
                out.append(contentsOf: kids)
                queue.append(contentsOf: kids)
            }
        }
        return out
    }

    /// Run `lsof -nP -iTCP -sTCP:LISTEN -p <csv>` and parse the port
    /// out of each result line's `NAME` column. Returns unique sorted
    /// ports.
    private static func listenPorts(forPids pids: [Int32]) -> [Int] {
        let csv = pids.map(String.init).joined(separator: ",")
        // `-Fn` gives a machine-readable form (one field per line, `n`
        // prefix = the name field). Easier to parse than the columnar
        // default output.
        //
        // `-a` is critical: without it lsof ORs the `-p` filter with the
        // `-iTCP -sTCP:LISTEN` filter, returning every listening socket
        // on the system. `-a` forces AND so we only see listening
        // sockets owned by our pids.
        guard let raw = runCapturing("/usr/sbin/lsof", [
            "-a",
            "-p", csv,
            "-nP",
            "-iTCP",
            "-sTCP:LISTEN",
            "-Fn"
        ]) else { return [] }
        var seen = Set<Int>()
        for line in raw.split(separator: "\n") {
            // Each line starts with a single-letter field code.
            //   p<pid>     — process record
            //   f<fd>      — file record
            //   n<name>    — name field, e.g. `*:5273` or `127.0.0.1:5273`
            //                or `[::1]:15432` for IPv6.
            guard let first = line.first, first == "n" else { continue }
            let value = line.dropFirst() // drop the `n` prefix
            if let port = parsePort(fromLsofName: String(value)) {
                seen.insert(port)
            }
        }
        return seen.sorted()
    }

    /// Parse `*:5273` / `127.0.0.1:5273` / `[::1]:15432` → 5273 / 15432.
    public static func parsePort(fromLsofName name: String) -> Int? {
        // Find the last `:` so IPv6 brackets don't confuse us.
        guard let colon = name.lastIndex(of: ":") else { return nil }
        let portStr = name[name.index(after: colon)...]
        // Strip any trailing arrow / state annotation lsof can attach
        // (rare with `-sTCP:LISTEN` filter, but defensive).
        let cleaned = portStr.prefix { $0.isNumber }
        return Int(cleaned)
    }

    /// Synchronous Process exec; returns stdout on success, nil otherwise.
    /// Suppresses stderr so a transient `lsof: ... no such process` warning
    /// during teardown doesn't pollute logs.
    private static func runCapturing(_ launchPath: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do {
            try p.run()
        } catch {
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
