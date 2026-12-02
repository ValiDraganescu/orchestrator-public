import AppKit
import Darwin
import Foundation
import SwiftUI

/// Watches the local HTTPS reverse-proxy daemon (Caddy/nginx, managed by
/// `setup-local-https.sh`) and exposes a one-click start affordance for
/// the sidebar when it's not running. We don't try to auto-start on app
/// launch — the daemon needs `sudo` to bind 443, and a silent prompt at
/// launch is hostile. Instead, the sidebar shows a chip that the user
/// can click to spawn a top-level terminal where they answer the sudo
/// prompt themselves. After that, the system LaunchDaemon's `KeepAlive`
/// + `RunAtLoad` take care of restarts across reboots.
@MainActor
public final class LocalProxyMonitor: ObservableObject {
    public init() {}

    public enum Status: Equatable {
        case unknown
        case running
        case stopped
        /// No subdomains configured; we don't surface anything since the
        /// proxy isn't needed yet.
        case notConfigured
    }

    @Published public private(set) var status: Status = .unknown

    private var pollTask: Task<Void, Never>?
    /// Cadence at which we re-check port 443. 5s is the same order of
    /// magnitude as `MCPStatusProbe`'s 3s probe — cheap enough to do
    /// regularly, slow enough to not show up in Activity Monitor.
    private let pollInterval: TimeInterval = 5

    public func start() {
        stop()
        pollTask = Task { @MainActor [weak self] in
            // First check is immediate so the chip appears (or doesn't)
            // right after launch rather than after a 5s lag.
            self?.checkNow()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(self?.pollInterval ?? 5) * 1_000_000_000)
                self?.checkNow()
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One-shot probe. Synchronous, off-the-main-thread for the socket
    /// connect. The result is published back on the main actor by the
    /// caller's context.
    public func checkNow() {
        Task.detached(priority: .utility) {
            let nextStatus = Self.computeStatus()
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.status != nextStatus {
                    self.status = nextStatus
                }
            }
        }
    }

    /// Decision tree:
    ///   1. If no subdomains are configured (Caddyfile/nginx.conf
    ///      missing or `domains.txt` empty), report `.notConfigured`
    ///      — there's nothing useful to start.
    ///   2. Otherwise, try to connect to 127.0.0.1:443 with a short
    ///      timeout. Success → `.running`. Refused → `.stopped`.
    ///
    /// `nonisolated` so it can run from the detached probe task. The
    /// underlying file reads (LocalhostSubdomains parsing) and socket
    /// syscalls are thread-safe.
    nonisolated private static func computeStatus() -> Status {
        let (_, mappings) = LocalhostSubdomains.listMappings()
        if mappings.isEmpty { return .notConfigured }
        return isPortListening(443) ? .running : .stopped
    }

    /// TCP-connect probe against 127.0.0.1:<port>. Connecting to a
    /// listening socket is a few milliseconds; connecting to a
    /// non-listening one returns ECONNREFUSED instantly. Bounded with a
    /// 200ms select() ceiling so a wedged listener (unlikely but
    /// possible) doesn't stall the poll. Public so the Web Servers
    /// screen can probe each mapped backend port with the same logic
    /// that guards 443 here.
    public nonisolated static func isPortListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        // Make the connect non-blocking so we can bound it via select().
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(clamping: port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, size)
            }
        }
        if connectResult == 0 { return true } // immediate success
        if errno != EINPROGRESS { return false } // refused / unreachable

        // Wait up to 200ms for the non-blocking connect to complete.
        var writeFds = fd_set()
        Self.fdZero(&writeFds)
        Self.fdSet(fd, &writeFds)
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        let selectResult = select(fd + 1, nil, &writeFds, nil, &tv)
        guard selectResult > 0 else { return false }

        // Check SO_ERROR to see if the connect actually succeeded.
        var so_error: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        let goErr = getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_error, &len)
        return goErr == 0 && so_error == 0
    }

    // fd_set bit manipulation — Swift doesn't import the FD_ZERO/FD_SET
    // C macros, so we set the relevant bit by hand. fd_set's internal
    // storage on Darwin is a tuple of Int32s totaling 1024 bits.
    nonisolated private static func fdZero(_ set: inout fd_set) {
        set = fd_set()
    }
    nonisolated private static func fdSet(_ fd: Int32, _ set: inout fd_set) {
        let index = Int(fd / 32)
        let bit = Int32(1) << (fd % 32)
        withUnsafeMutablePointer(to: &set.fds_bits) { ptr in
            let buf = UnsafeMutableRawPointer(ptr)
                .assumingMemoryBound(to: Int32.self)
            buf[index] |= bit
        }
    }

    /// Path to the system LaunchDaemon plist installed by `setup-local-https.sh`.
    /// The plist is what we tell `launchctl bootstrap` to load.
    public nonisolated static var launchDaemonPlistPath: String {
        "/Library/LaunchDaemons/com.local-dev.caddy.plist"
    }

    /// Whether the LaunchDaemon plist is actually installed. The sidebar
    /// only surfaces the "Start" affordance when it exists; otherwise we
    /// don't know how to start the proxy at all.
    public nonisolated static func launchDaemonPlistExists() -> Bool {
        FileManager.default.fileExists(atPath: launchDaemonPlistPath)
    }

    /// Spawn a top-level terminal under `root` that runs the load
    /// command. The user types their sudo password in that terminal. We
    /// don't try to `os.system` the sudo'd launchctl call ourselves —
    /// modal sudo prompts from a GUI app are awful. Returns the spawned
    /// terminal's id, or nil if no project root is open.
    ///
    /// The command flow runs in two phases:
    ///
    /// 1. User-level: resolve the caddy binary the plist points to. If
    ///    it lives in the nix store (`/nix/store/...`), it has no code
    ///    signature, and AppleMobileFileIntegrity (AMFI) refuses to let
    ///    launchd exec unsigned binaries as a system daemon (the
    ///    launchctl error reads as the opaque "Input/output error: 5").
    ///    Copy it into `~/.local/dev-certs/bin/` and ad-hoc sign it —
    ///    no sudo needed for this step since the destination is
    ///    user-writable.
    /// 2. Sudo: rewrite the plist's `ProgramArguments[0]` to point at
    ///    the signed copy (via `plutil -replace`), then
    ///    `launchctl bootkick system <plist>` — which unloads any stale
    ///    bootstrap before loading the fresh one (avoids the
    ///    "already bootstrapped → Input/output error 5" trap when the
    ///    user already tried `bootstrap` once with the unsigned binary
    ///    and left a partial entry behind).
    ///
    /// After this, `KeepAlive=true` + `RunAtLoad=true` in the plist
    /// keep caddy alive across reboots without further Orchestrator
    /// involvement.
    @discardableResult
    public func startViaTerminal(store: TerminalStore) -> UUID? {
        // Pick a root to host the spawned terminal. Prefer the currently
        // selected project so it shows up where the user expects.
        let root: RootProject? = store.selectedRoot() ?? store.roots.first
        guard let root else { return nil }
        guard Self.launchDaemonPlistExists() else { return nil }

        let session = store.addChild(ofRoot: root, autoSelect: true)
        session.setCustomTitle("local-https-proxy: start")
        store.scheduleSave()

        let line = Self.buildStartCommand()

        // Same 250ms ramp the `createLocalhostSubdomain` flow uses to
        // wait for the PTY to be ready before piping a command into it.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak session, weak self] in
            session?.view?.send(txt: line + "\n")
            // Kick a check shortly after so the chip flips back to
            // `.running` as soon as caddy binds 443.
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3)) {
                self?.checkNow()
            }
        }

        return session.id
    }

    /// Compose the one-liner the user runs in the spawned terminal. Kept
    /// as a pure function so it can be unit-tested if we ever want to.
    public nonisolated static func buildStartCommand() -> String {
        // Bash heredoc is the cleanest way to fit a multi-step script
        // into a single line that survives PTY pasting (the PTY sees
        // characters verbatim, no shell-parsing).
        return """
        bash -c 'set -e; PLIST=\(launchDaemonPlistPath); SIGNED_DIR=$HOME/.local/dev-certs/bin; mkdir -p "$SIGNED_DIR"; CURRENT=$(/usr/libexec/PlistBuddy -c "Print :ProgramArguments:0" "$PLIST"); CADDY_REAL=$(readlink -f "$CURRENT" 2>/dev/null || echo "$CURRENT"); echo "current: $CURRENT"; echo "resolved: $CADDY_REAL"; SIGNED="$SIGNED_DIR/caddy"; if [ ! -f "$SIGNED" ] || [ "$CADDY_REAL" -nt "$SIGNED" ]; then echo "copying + ad-hoc signing caddy..."; cp -f "$CADDY_REAL" "$SIGNED"; chmod +x "$SIGNED"; codesign --sign - --force "$SIGNED"; fi; if [ "$CURRENT" != "$SIGNED" ]; then echo "plist points elsewhere; updating ProgramArguments[0]"; sudo /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $SIGNED" "$PLIST"; fi; echo "loading daemon..."; sudo launchctl bootout system "$PLIST" 2>/dev/null || true; sudo launchctl bootstrap system "$PLIST"; sleep 1; sudo launchctl print system/com.local-dev.caddy | head -20 || true; echo "done."'
        """
    }
}
