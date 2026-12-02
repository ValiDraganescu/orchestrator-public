import Foundation

/// Process-wide settings the app needs before it starts any terminal or
/// talks to any agent. `install()` once, early (`TerminalStore.init`).
///
/// **SIGPIPE is ignored.** Writing to a socket or pipe whose reader is gone
/// raises SIGPIPE, and its default action kills the process without a
/// crash report. The app writes to many such peers: every agent's
/// `orc mcp` connection, `claude -p` stdin. One agent going away mid-write
/// killed the app (2026-10-13 21:02, launchd: "exited due to SIGPIPE |
/// sent by Orchestrator"). Ignored, the write fails with EPIPE instead.
///
/// **Forked children start clean.** SwiftTerm starts a terminal with
/// `forkpty` + `execve`, which hands the shell every descriptor the app
/// has open that isn't close-on-exec (`Pipe()` ends, sockets, files) and
/// the ignored SIGPIPE. A shell started while `Worktrees.runGit` read
/// git's output kept the pipe's write end, so the read never hit EOF and
/// the launch git probe hung for the life of that terminal (2026-10-13:
/// the worktree picker vanished for every project after the stuck one).
/// A `pthread_atfork` child handler marks every descriptor above stderr
/// close-on-exec and restores SIGPIPE's default, before `forkpty` wires
/// the pty to 0–2 (`dup2` clears the flag on those). The parent is
/// untouched. Covers every `fork` in the process.
public enum ProcessHygiene {
    private static let capacity = 8192
    /// Allocated in the parent: the child handler may not allocate.
    nonisolated(unsafe) private static var fds: UnsafeMutablePointer<proc_fdinfo>?
    nonisolated(unsafe) private static var installed = false
    private static let lock = NSLock()

    /// Idempotent.
    public static func install() {
        lock.withLock {
            guard !installed else { return }
            installed = true
            signal(SIGPIPE, SIG_IGN)
            fds = .allocate(capacity: capacity)
            pthread_atfork(nil, nil, forkChild)
        }
    }

    /// Runs in the child between `fork` and `exec`: async-signal-safe
    /// calls only (`signal`, `proc_pidinfo` and `fcntl` are plain syscalls).
    static let forkChild: @convention(c) () -> Void = {
        signal(SIGPIPE, SIG_DFL)
        let stride = Int32(MemoryLayout<proc_fdinfo>.stride)
        if let fds = ProcessHygiene.fds {
            let size = Int32(ProcessHygiene.capacity) * stride
            let bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fds, size)
            if bytes > 0, bytes < size {
                for i in 0..<Int(bytes / stride) where fds[i].proc_fd > 2 {
                    ProcessHygiene.markCloseOnExec(fds[i].proc_fd)
                }
                return
            }
        }
        // Listing failed or overflowed: walk the table.
        for fd in 3..<min(getdtablesize(), 65_536) { markCloseOnExec(fd) }
    }

    private static func markCloseOnExec(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0, flags & FD_CLOEXEC == 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
    }
}
