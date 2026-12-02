import AppKit
import Darwin
import Foundation
import SwiftTerm

/// Lifecycle status of a `RunSession`. The state machine is:
///
///   idle ─spawn()→ starting ─first PTY burst→ running
///                                              ↓ process exits
///                              exitedZero ──── or ──── exitedNonZero(code)
///
/// `exitedNonZero` is **failure-sticky** — the underlying Session is kept
/// alive so the bottom-pane tab can keep displaying its scrollback until
/// the user dismisses it. `exitedZero` triggers a 500ms-delayed teardown
/// so the UI can close the tab cleanly.
public enum RunStatus: Equatable {
    case idle
    case starting
    case running
    case exitedZero
    case exitedNonZero(Int32)

    /// True if the underlying Session is being kept alive after exit so the
    /// user can read the failure output. The UI uses this to decide whether
    /// to draw a red status dot and whether the tab's close button reads
    /// "Dismiss" vs the normal X.
    public var isFailureSticky: Bool {
        switch self {
        case .exitedNonZero: return true
        default: return false
        }
    }
}

/// Wraps a hidden `TerminalSession` (kind: .run) that owns the PTY for a
/// single `RunConfig`. Status transitions are `@Published` so sidebar rows
/// and the bottom-pane tab observe them via `@ObservedObject` and update on
/// the main runloop.
///
/// Threading: PTY-side callbacks (`onTerminate`, `onFirstOutput`) can fire
/// off the main thread depending on SwiftTerm's delivery. Every state
/// mutation is wrapped in `Task { @MainActor in ... }` per CLAUDE.md →
/// "Render-cycle safety".
@MainActor
public final class RunSession: ObservableObject, Identifiable {
    public let id: UUID = UUID()
    /// Project that owns this run. Used by `TerminalStore` to bucket runs
    /// per project and by the sidebar to slot the row under the right root.
    public let projectID: UUID
    /// Project root cwd. Used as the spawn directory when `config.cwd` is
    /// nil and as the addressing key for control / MCP tools.
    public let projectRoot: String
    public let configName: String
    /// Linked worktree the run executes in (normalized root path); nil =
    /// the main checkout. Part of the run's identity with `projectRoot` +
    /// `configName`, so one config can run in several checkouts at once.
    public let checkoutPath: String?

    @Published public var status: RunStatus = .idle
    /// The hidden Session backing the PTY. Non-nil between spawn and the
    /// final teardown — failure-sticky runs keep this alive after the
    /// underlying process exits so the SwiftTerm view's scrollback is still
    /// readable. Cleared by `dismiss()` (failure-sticky) or by the 500ms
    /// post-zero-exit auto-cleanup.
    @Published public var session: TerminalSession?
    /// TCP ports the run is currently listening on. Union of the config's
    /// declared `ports` (surfaced immediately on spawn for fast UI feedback)
    /// and the lsof poller's discoveries (catches whatever the framework
    /// actually binds — vite's auto-picked port etc.). Cleared on teardown.
    @Published public var detectedPorts: [Int] = []

    /// Per-run socket path. Inherited from the owning project so any tools
    /// the run command spawns (claude code, orc CLI, etc.) reach the right
    /// listener.
    private let projectSocketPath: String

    /// Back-reference to the owning store so the exit-zero cleanup path can
    /// drop `self` from `store.runs` after the underlying Session is torn
    /// down. Weak to avoid a retain cycle — the store owns us via the
    /// `runs` array, and on app shutdown the store's deinit chain runs
    /// before ours. Set by `TerminalStore.startRun` at construction time.
    weak var store: TerminalStore?

    /// Pending restart guarded so two concurrent restart() calls don't race.
    private var restartTask: Task<Void, Never>?
    /// Set by `stop()`: the exit that follows is the user's stop, not a
    /// failure, so the run goes away like a clean exit.
    private var stopRequested = false
    /// Pending exit-zero auto-cleanup so a fast restart can cancel it.
    private var exitZeroCleanupTask: Task<Void, Never>?
    /// Polls `lsof` against the run's process group every few seconds while
    /// `.running` to discover bound TCP ports. Cancelled by stop/dismiss/
    /// teardown; restarted by `spawn()`.
    private var portPollTask: Task<Void, Never>?

    public init(projectID: UUID, projectRoot: String, projectSocketPath: String, configName: String, checkoutPath: String? = nil) {
        self.projectID = projectID
        self.projectRoot = projectRoot
        self.checkoutPath = checkoutPath
        self.projectSocketPath = projectSocketPath
        self.configName = configName
    }

    // MARK: - Spawn

    /// Materialize a hidden `TerminalSession` (kind: .run), start its shell,
    /// and feed the config's `command` into the PTY. Status transitions
    /// idle → starting → running as the child's first output arrives.
    ///
    /// The cwd resolves against the run's checkout (`resolvedCwd`).
    public func spawn(config: RunConfig) {
        // No-op if a session is already live. The UI is expected to either
        // call `restart()` to re-spawn, or `stop()` first.
        if session != nil { return }
        // Defensive: cancel a pending exit-zero cleanup before re-spawning.
        // The Task.isCancelled guard inside the cleanup body short-circuits
        // tearDownSession + status reset + removeRun, so a fast spawn after
        // a clean exit doesn't race the timer into nilling the fresh
        // session or evicting `self` from the store.
        exitZeroCleanupTask?.cancel()
        exitZeroCleanupTask = nil
        status = .starting

        let resolvedCwd = Self.resolvedCwd(config.cwd, projectRoot: projectRoot, checkout: checkoutPath)

        let s = TerminalSession(
            projectID: projectID,
            projectSocketPath: projectSocketPath,
            parent: nil,
            initialCwd: resolvedCwd,
            customTitle: "run:\(configName)",
            kind: .run
        )
        // The config's env set (the project's active one by default), then
        // its own ad hoc `env` on top.
        s.envSetEnvironment = store?.runEnvSetEnvironment(forProjectID: projectID, envSet: config.envSet) ?? [:]
        s.environmentOverrides = config.env
        // Run the command AS the PTY process (not typed into a persistent
        // shell). This is what makes the run's status truthful — the PTY
        // closes when the command finishes — and what makes Stop kill the
        // command's own process group instead of an idle parked shell.
        s.runExecCommand = Self.resolvedCommand(config.command, projectRoot: projectRoot, checkout: checkoutPath)
        self.session = s
        // Seed declared ports immediately so the UI shows subdomain links
        // before the framework has actually bound. The poller will union in
        // anything the process actually opens.
        self.detectedPorts = (config.ports ?? []).sorted()
        startPortPolling()

        // Capture self weakly in the callbacks — TerminalSession outlives
        // RunSession only in pathological teardown, but defensive weak-self
        // is the project's standard pattern.
        s.resume(
            onCwdChange: { _ in
                // Hidden run sessions don't need to scheduleSave on cwd
                // changes — they're not persisted.
            },
            onTerminate: {
                // SwiftTerm's processTerminated may already be on the main
                // runloop here (the delegate hop fires through dispatch),
                // but we re-wrap defensively. The exit-code-aware
                // counterpart below carries the actual code.
            },
            onProcessExit: { [weak self] exitCode in
                Task { @MainActor [weak self] in
                    self?.handleProcessExit(exitCode: exitCode)
                }
            },
            onFirstOutput: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleFirstOutput()
                }
            }
        )
    }

    /// Where a run starts: the checkout (worktree, else the project root),
    /// with a relative `cwd` resolved inside it. An absolute `cwd` inside
    /// the main checkout maps to the same place in the worktree; any other
    /// absolute path is used as-is.
    public nonisolated static func resolvedCwd(_ cwd: String?, projectRoot: String, checkout: String?) -> String {
        let base = checkout ?? projectRoot
        guard let raw = cwd, !raw.isEmpty else { return base }
        guard raw.hasPrefix("/") else { return (base as NSString).appendingPathComponent(raw) }
        guard let checkout else { return raw }
        let root = WorktreeTeamGrouping.normalize(projectRoot)
        let path = WorktreeTeamGrouping.normalize(raw)
        if path == root { return checkout }
        if path.hasPrefix(root + "/") { return checkout + path.dropFirst(root.count) }
        return raw
    }

    /// The command as it runs in the run's checkout: absolute paths into the
    /// main checkout (`make -C /repo game`) point at the same place in the
    /// worktree, like `resolvedCwd`. Only whole path components match, so a
    /// sibling such as `/repo-worktrees/x` is left alone.
    public nonisolated static func resolvedCommand(_ command: String, projectRoot: String, checkout: String?) -> String {
        guard let checkout else { return command }
        let root = WorktreeTeamGrouping.normalize(projectRoot)
        guard root != "/", !root.isEmpty, root != checkout else { return command }
        let pattern = NSRegularExpression.escapedPattern(for: root) + "(?![A-Za-z0-9._\\-])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return command }
        let range = NSRange(command.startIndex..., in: command)
        return regex.stringByReplacingMatches(in: command, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: checkout))
    }

    private func handleFirstOutput() {
        // Only the first transition matters; ignore stray callbacks after
        // restart races. (TerminalHostView guarantees one-shot delivery
        // per view; this is belt-and-braces.)
        if case .starting = status {
            status = .running
        }
    }

    private func handleProcessExit(exitCode: Int32?) {
        // Cancel any pending exit-zero cleanup from a prior cycle.
        exitZeroCleanupTask?.cancel()
        exitZeroCleanupTask = nil

        if stopRequested {
            stopRequested = false
            // A restart's loop sees the exit and respawns.
            guard restartTask == nil else { return }
            tearDownSession()
            status = .idle
            store?.removeRun(self)
            return
        }

        let code = exitCode ?? -1
        if code == 0 {
            status = .exitedZero
            // Auto-teardown after 500ms so the UI tab closes cleanly per
            // US-004. The brief notes the UI also handles its tab close —
            // the timer here is the model-side cleanup that drops the
            // Session reference AND removes `self` from the store's `runs`
            // array. Without the store removal a "cleaned-up" config
            // becomes an .idle zombie that the next startRun mistakes for
            // a live entry and tries to re-spawn through, leaving the
            // dead RunSession in place.
            //
            // Suppress the cleanup when a `restart()` cycle is in flight:
            // the restart loop owns teardown+respawn in that window, and
            // scheduling cleanup here would race it (the timer could fire
            // BEFORE the restart loop's next poll, evicting `self` from
            // `store.runs` while the loop is mid-spawn, leaving the new
            // process invisible). `restartTask` is set the moment restart()
            // launches its Task and cleared by the loop after spawn()
            // returns — non-nil ⇒ active restart cycle.
            if restartTask == nil {
                let task = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.tearDownSession()
                    self.status = .idle
                    self.store?.removeRun(self)
                }
                exitZeroCleanupTask = task
            }
        } else {
            status = .exitedNonZero(code)
            // Failure-sticky: keep `self.session` alive so the SwiftTerm
            // view scrollback remains readable. `dismiss()` is the user's
            // explicit teardown path.
        }
    }

    // MARK: - Stop

    /// Stop the command's whole process tree (`signalProcessTree`: every
    /// descendant in any process group, so servers a launcher put in their
    /// own groups go too; SIGKILL chaser after 750ms). The PTY and the exit
    /// monitor stay up, so the exit arrives through `handleProcessExit`,
    /// which removes the run (`stopRequested`). Calling the host view's
    /// `terminateProcessGroup()` here would cancel that monitor: the exit
    /// was never reported and the run said "Running" forever.
    public func stop() {
        guard let s = session, let view = s.view else { return }
        guard s.isRunning else {
            // Already exited (a failure-sticky run): nothing to signal.
            if restartTask == nil {
                tearDownSession()
                status = .idle
                store?.removeRun(self)
            }
            return
        }
        stopRequested = true
        view.signalProcessTree()
        // Safety net: a shell that somehow survives SIGKILL, or an exit
        // that never gets reported, still leaves the run stopped.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, self.stopRequested, self.session === s else { return }
            self.handleProcessExit(exitCode: nil)
        }
    }

    // MARK: - Restart

    /// Stop the current process (if any), wait for actual exit (up to 3s),
    /// clear the SwiftTerm buffer, and respawn. Spec per US-003: a new
    /// bottom-pane tab is NOT created; the existing tab's PTY is reused
    /// and its scrollback is cleared.
    ///
    /// Re-entrancy: a second restart() call while one is in flight is
    /// coalesced — the second call's config wins (most-recent intent).
    public func restart(config: RunConfig) {
        restartTask?.cancel()
        // Cancel any pending exit-zero cleanup BEFORE the restart loop runs.
        // Otherwise the 500ms timer can fire mid-loop, tear the session
        // down AND evict `self` from `store.runs` — the subsequent
        // `spawn()` then wires up a fresh TerminalSession on a RunSession
        // that's no longer in the store, leaving the new process invisible
        // (no sidebar row, no bottom-pane tab) until app quit. The
        // Task.isCancelled guard in the cleanup body short-circuits the
        // teardown so the live process keeps running through the restart.
        exitZeroCleanupTask?.cancel()
        exitZeroCleanupTask = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            // If a session is alive, kick off the stop and wait for the
            // process-exit callback (which clears self.session) before
            // respawning. The 3s ceiling matches the host view's SIGKILL
            // chaser cadence — by then the kernel will have reaped
            // anything that ignored SIGTERM.
            if let session = self.session {
                self.stop()
                // Wait for the exit (the SIGKILL chaser lands at 750ms).
                let deadline = Date().addingTimeInterval(3.0)
                while session.isRunning, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if Task.isCancelled { return }
                }
                self.stopRequested = false
                self.tearDownSession()
            }
            if Task.isCancelled { return }
            // Re-spawn under the same RunSession identity. SwiftTerm
            // scrollback lives in the per-Session view; since we tore
            // down and built a fresh Session, the new view starts empty —
            // matching the "scrollback cleared" requirement implicitly
            // without needing TerminalHostView.clearBuffer().
            self.spawn(config: config)
            // Clear our own slot so a future natural exit-0 (the new
            // process running to completion cleanly) schedules cleanup
            // again. Guard with `!Task.isCancelled` — a re-entrant
            // restart() cancels this Task before assigning a new one to
            // `restartTask`, so a cancelled state means "another loop
            // owns the slot now, don't touch it". `Task` is a struct so
            // there's no identity comparison; this cancellation check is
            // the equivalent.
            if !Task.isCancelled {
                self.restartTask = nil
            }
        }
        restartTask = task
    }

    // MARK: - Dismiss

    /// Tear down the underlying Session and return to `.idle`. Called by
    /// the UI when the user closes a failure-sticky tab, OR by the
    /// store-level `stopAllRuns()` on app quit.
    public func dismiss() {
        exitZeroCleanupTask?.cancel()
        exitZeroCleanupTask = nil
        restartTask?.cancel()
        restartTask = nil
        portPollTask?.cancel()
        portPollTask = nil
        // If the underlying process is still running (dismiss called on a
        // live run, not just a failure-sticky one), SIGTERM first.
        if let s = session, s.isRunning, let view = s.view {
            view.terminateProcessGroup()
        }
        tearDownSession()
        status = .idle
    }

    private func tearDownSession() {
        portPollTask?.cancel()
        portPollTask = nil
        if let s = session {
            s.terminate()
        }
        session = nil
        detectedPorts = []
    }

    // MARK: - Port detection (lsof polling)

    /// Start polling the process group for listening TCP ports. Runs every
    /// 3 seconds while a session is alive; merges results with the config's
    /// declared `ports`. Calling this when a poller is already in flight
    /// cancels the existing one first, so it's safe across spawn/restart.
    private func startPortPolling() {
        portPollTask?.cancel()
        let declared = detectedPorts // ports seeded from config.ports
        portPollTask = Task { @MainActor [weak self] in
            // First poll is delayed so the shell + framework have time to
            // actually call bind(2). Vite typically binds within 300-800ms.
            try? await Task.sleep(nanoseconds: 800_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                let pid = self.session?.view?.process?.shellPid ?? 0
                if pid > 0 {
                    // lsof is synchronous and the poll is rare (every 3s),
                    // but hop off the main actor while it runs so we don't
                    // jank the UI on a slow machine.
                    let detected = await Task.detached(priority: .utility) {
                        PortDetector.discover(shellPid: pid)
                    }.value
                    let merged = Self.merge(declared: declared, detected: detected)
                    if merged != self.detectedPorts {
                        self.detectedPorts = merged
                    }
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// Union + sort. Declared ports always appear (even if the framework
    /// hasn't bound yet); detected ports cover whatever the user didn't
    /// pre-declare (vite's auto-picked port, tsx server, etc.).
    private static func merge(declared: [Int], detected: [Int]) -> [Int] {
        var set = Set(declared)
        for p in detected { set.insert(p) }
        return set.sorted()
    }

    // MARK: - Output buffer access (Phase C tail / search)
    //
    // SwiftTerm's per-Terminal buffer is the source of truth — no extra ring
    // buffer to maintain in lockstep with the PTY. `getBufferAsData()` joins
    // every buffer line with `\n` and returns UTF-8. For failure-sticky runs
    // the underlying Session is kept alive after exit, so the buffer remains
    // queryable until `dismiss()`. For idle / torn-down runs (`exitedZero`
    // post-cleanup, never-started) the buffer is gone — return empty so the
    // caller reports `status: idle` with no lines.
    //
    // Cap of 10,000 lines per the PRD Performance section: the SwiftTerm
    // scrollback is configured similarly, but we cap defensively in case the
    // upstream default ever grows.

    /// Max lines exposed to `tail_run_output` / `search_run_output`. Per the
    /// PRD Performance section: agents should not treat this as a log-archive
    /// surface.
    public static let maxBufferLines: Int = 10_000

    /// Return the last `count` non-trailing-blank lines from the underlying
    /// PTY scrollback. Empty array when the session has been torn down.
    public func tailLines(_ count: Int) -> [String] {
        let all = allBufferLines()
        guard !all.isEmpty else { return [] }
        let n = max(0, min(count, all.count))
        return Array(all.suffix(n))
    }

    /// All buffered lines (post-trailing-blank-trim), capped at
    /// `maxBufferLines`. Used by both `tailLines` and the search path.
    public func allBufferLines() -> [String] {
        guard let v = session?.view else { return [] }
        let term = v.getTerminal()
        let data = term.getBufferAsData()
        guard let raw = String(data: data, encoding: .utf8) else { return [] }
        // `getBufferAsData` appends a trailing newline after every line and
        // pads the active region with blank lines. Split, drop the trailing
        // empty element from the final newline, then strip any blank tail.
        var lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if lines.count > Self.maxBufferLines {
            lines = Array(lines.suffix(Self.maxBufferLines))
        }
        return lines
    }
}
