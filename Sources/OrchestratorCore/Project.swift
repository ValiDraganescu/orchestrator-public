import Combine
import Darwin
import Foundation
import OrchestratorShared

/// A project container: owns a working directory, a custom title, and a
/// subtree of `TerminalSession`s, but does NOT itself run a shell.
///
/// Phase 4 (per-project MCP isolation): every project has a dedicated
/// control socket at `~/Library/Application Support/Orchestrator/sockets/<id>.sock`,
/// exposed via `controlSocketPath`. A session spawned under a project carries
/// that socket path in its shell env (`ORCHESTRATOR_SOCKET`), so the `orc mcp`
/// subprocess connects to the project's listener, not a global one.
@MainActor
public final class RootProject: ObservableObject, Identifiable {
    public let id: UUID
    @Published public var customTitle: String?
    @Published public var cwd: String
    @Published public var children: [TerminalSession] = []

    /// Cached "is this project's cwd a git repo?" flag, populated lazily on
    /// first access (and refreshable via `refreshIsGitRepo`). The check
    /// itself spawns a `git rev-parse` — too expensive to run from a
    /// SwiftUI `body` evaluation, and the answer doesn't change for the
    /// life of the project unless the user runs `git init` themselves, so
    /// a cache is correct here.
    @Published public private(set) var isGitRepo: Bool = false
    private var isGitRepoChecked: Bool = false

    /// Orchestrator-scoped default branch used by the kanban play-button's
    /// **Worktree dispatch** (PRD_18). Distinct from the GitHub-default
    /// branch and from the git-current branch — this is the user's explicit
    /// pick from the sidebar info pane. `nil` means **Unset** per
    /// `defaultBranchReadiness`; the play button stays disabled until the
    /// user picks a branch. Persisted in `state.json` as an additive
    /// optional field on `PersistedRootV5` (no schema bump).
    @Published public var defaultBranch: String?

    /// Number of times the user has selected this project from the
    /// sidebar — the input to the **By Usage** sort mode (PRD_28).
    /// Persisted in `state.json` as an additive optional on
    /// `PersistedRootV5` (no schema bump); a `nil` on disk rehydrates to
    /// `0`.
    @Published public var usageCount: Int = 0

    /// Wall-clock time of the most recent selection of this project, or
    /// `nil` if the project has never been selected. Persisted as an
    /// additive optional on `PersistedRootV5`. Used by the **By Usage**
    /// sort to break ties / decay by recency in later PRD_28 slices.
    @Published public var lastSelectedAt: Date?

    /// Claude profile (`ClaudeProfile.id`) this project's Claudes run under
    /// — in-app spawns and `orc adopt` alike. `nil` = the master
    /// `~/.claude`. Persisted as an additive optional on `PersistedRootV5`.
    /// Read at spawn time only: changing it never touches running Claudes.
    @Published public var claudeProfileID: UUID?
    /// Grok account for this project's Grok agents (`GrokProfileChoice`):
    /// by default the Grok profile named like the Claude profile. Persisted
    /// as `PersistedRootV5.grokProfile` (additive optional).
    @Published public var grokProfile: GrokProfileChoice = .followClaude

    /// What a manager agent does with a worker's worktree branch once it
    /// accepts the result (`WorkerIntegration`, read by `orc-delegate`
    /// through `project_settings`). Persisted as
    /// `PersistedRootV5.workerIntegration` (additive optional, nil = handoff).
    @Published public var workerIntegration: WorkerIntegration = .handoff

    /// Team-sidebar tint per worktree, keyed by normalized worktree path →
    /// `WorktreeColor` raw value. Persisted as an additive optional on
    /// `PersistedRootV5`; see `WorktreeColors.swift`.
    @Published public var worktreeColors: [String: String] = [:]

    /// The project's env sets (`EnvSet`: id + name; variables in the
    /// Keychain) and the one new terminals start with (nil = none).
    /// Persisted as `PersistedRootV5.envSets` / `activeEnvSetID` (additive
    /// optionals). See `Sources/OrchestratorCore/EnvSets/CLAUDE.md`.
    @Published public var envSets: [EnvSet] = []
    @Published public var activeEnvSetID: UUID?

    public func envSet(_ id: UUID?) -> EnvSet? {
        guard let id else { return nil }
        return envSets.first { $0.id == id }
    }

    public func envSet(named name: String) -> EnvSet? {
        envSets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Where the user was in this project (selected row, Team worktree
    /// scope, Workspace/Files). Plain stored state: `AppState` owns the
    /// reads/writes and publishes them. Persisted as an additive optional
    /// on `PersistedRootV5`; see `ProjectNavigation`.
    public var navigation = ProjectNavigation()

    /// Order of the linked worktrees' tabs (normalized paths), set by
    /// dragging a tab; worktrees not in it follow in git's order.
    /// Persisted as `PersistedRootV5.worktreeOrder` (additive optional).
    @Published public var worktreeOrder: [String] = []

    /// Which checkout's agent made each linked worktree (normalized
    /// worktree path → normalized checkout path, the project root for the
    /// main checkout), recorded when an agent calls `create_worktree` or
    /// spawns an agent into a worktree. The worktree picker nests a
    /// worktree under its owner, after that agent has closed too.
    /// Persisted as `PersistedRootV5.worktreeOwners` (additive optional).
    @Published public var worktreeOwners: [String: String] = [:]

    /// Order of the Lab's session tabs (session UUIDs, `run:<config>`), set
    /// by dragging a tab; tabs not in it follow in their default order.
    /// Persisted as `PersistedRootV5.sessionTabOrder` (additive optional).
    @Published public var sessionTabOrder: [String] = []

    /// Plain terminals (session UUIDs) and runs (`run:<config>`) marked
    /// favorite: they leave the Terminals / Runs dropdowns and sit with the
    /// agents in the tab bar, ordered with them (`sessionTabOrder`).
    /// Persisted as `PersistedRootV5.favoriteTabs` (additive optional).
    @Published public var favoriteTabs: [String] = []

    /// Linked git worktrees of this project (`git worktree list`), so the
    /// worktree picker can offer one before any agent runs in it. Refreshed
    /// off-main by `refreshLinkedWorktrees()`; not persisted.
    @Published public private(set) var linkedWorktrees: [LinkedWorktree] = []

    /// Cached list of local git branch short names, populated by
    /// `refreshLocalBranches()` and consumed by the kanban play-button's
    /// **Worktree dispatch** readiness derivation (PRD_18 TASK_1), the
    /// default-branch picker (TASK_3), and the dispatcher gating
    /// (TASK_5). Same discipline as `isGitRepo`: the probe spawns `git`,
    /// which must NEVER run from a SwiftUI `body` evaluation, so the
    /// refresh hops to a detached task and writes back via
    /// `applyLocalBranches(_:)` on the main actor.
    ///
    /// Deliberately not persisted: cheap to recompute on launch and stale
    /// entries would only mislead consumers (deleted/renamed branches
    /// would linger in the picker).
    @Published public private(set) var localBranches: [String] = []
    private var localBranchesChecked: Bool = false

    /// Cached short ref of the project's current git branch — the value the
    /// branch-bar (PRD_26) renders. `nil` means **detached HEAD** (or "not
    /// yet probed"); the bar reads `nil` as the trigger to render the
    /// `detached` fallback label. Populated by `refreshCurrentBranch()`,
    /// same off-main / publish-on-main discipline as `localBranches`.
    ///
    /// Deliberately not persisted: the working tree's HEAD can change out
    /// from under the app between launches (a checkout in a Terminal.app
    /// window, a tool that moves HEAD), so a stale persisted value would
    /// mislead the bar. Cheap to recompute on launch.
    @Published public private(set) var currentBranch: String?
    private var currentBranchChecked: Bool = false

    public init(
        id: UUID = UUID(),
        cwd: String,
        customTitle: String? = nil,
        defaultBranch: String? = nil,
        usageCount: Int = 0,
        lastSelectedAt: Date? = nil,
        claudeProfileID: UUID? = nil,
        worktreeColors: [String: String] = [:]
    ) {
        self.id = id
        self.claudeProfileID = claudeProfileID
        self.worktreeColors = worktreeColors
        self.cwd = cwd
        self.customTitle = customTitle
        self.defaultBranch = defaultBranch
        self.usageCount = usageCount
        self.lastSelectedAt = lastSelectedAt
        armActivityObserver()
    }

    // MARK: - Activity-indicator publish propagation (PRD_28 TASK_4)
    //
    // The Projects sidebar's `RootRow` shows a binary "any session
    // running" dot derived via `anySessionRunning(in: children)`. That
    // walk reads `TerminalSession.isRunning`, a `@Published` on a
    // *separate* object — a descendant flipping `isRunning` bumps the
    // session's `objectWillChange`, NOT this `RootProject`'s, so a row
    // bound only to the `RootProject` (`@ObservedObject`) would not
    // redraw.
    //
    // This mirrors the `TerminalStore.notifyChanged()` pattern (a child
    // `@Published` mutation that affects a parent-level projection is
    // re-published on the parent so its observers re-render). Here the
    // "parent" is the `RootProject` itself: we subscribe to every
    // descendant session's `$isRunning` (the activity input) and
    // `$children` (tree-shape changes) and re-emit on our own
    // `objectWillChange`. We deliberately do NOT forward a session's
    // catch-all `objectWillChange` — that fires on every cwd poll and
    // would redraw the row for changes the dot doesn't depend on.
    //
    // RECURSION SAFETY. The subscription set must be re-armed whenever
    // the tree shape changes (`$children` at any depth) so a newly-spawned
    // or removed session is covered. The hazard: re-arming *synchronously*
    // from inside a `$children` sink re-subscribes to `$children` while
    // Combine is still delivering through the old subscription, which can
    // recurse. So re-arm is ALWAYS deferred to the next runloop tick via
    // `scheduleReArm()` — never called synchronously from within a sink.
    // A freshly-added session cannot have a running PTY within one tick,
    // so the brief re-arm delay is never observable as a missed dot.

    private var activityCancellables: Set<AnyCancellable> = []
    /// Set while a re-arm is already queued, so a burst of `children`
    /// mutations coalesces into a single rebuild.
    private var activityReArmScheduled = false

    /// Queue a re-arm for the next runloop tick. Coalesced — multiple
    /// calls before the tick fires rebuild the subscription set once.
    /// Deferred (never synchronous) so a `$children` sink never triggers
    /// re-subscription while Combine is mid-delivery.
    private func scheduleReArm() {
        guard !activityReArmScheduled else { return }
        activityReArmScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activityReArmScheduled = false
            self.armActivityObserver()
        }
    }

    /// (Re)build the subscription set against the current `children`
    /// subtree. Observes this root's and every descendant session's
    /// `$children` (tree-shape changes → schedule a re-arm) plus every
    /// descendant session's `$isRunning` (the activity input → forward
    /// to `objectWillChange`). Idempotent — replaces the prior set.
    ///
    /// Called once from `init` and thereafter only from `scheduleReArm`
    /// on a runloop tick, never synchronously from inside a sink.
    private func armActivityObserver() {
        activityCancellables.removeAll(keepingCapacity: true)

        // Structural changes to the root's own `children`. `.dropFirst()`
        // skips `@Published`'s synchronous on-subscribe emission so the
        // sink fires only on a genuine mutation. The re-arm is deferred
        // via `scheduleReArm` — see RECURSION SAFETY above.
        $children
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.scheduleReArm()
            }
            .store(in: &activityCancellables)

        // Every descendant session, any depth.
        //   - `$isRunning`: the activity input — forward straight to our
        //     `objectWillChange` so `RootRow` recomputes its dot.
        //   - `$children`: a nested spawn/removal — schedule a re-arm so
        //     the new subtree is observed.
        // `.dropFirst()` on both skips `@Published`'s on-subscribe
        // emission of the current value (which would otherwise redraw
        // the row, and schedule a re-arm, on every single arm).
        func subscribe(_ sessions: [TerminalSession]) {
            for s in sessions {
                s.$isRunning
                    .dropFirst()
                    .sink { [weak self] _ in self?.objectWillChange.send() }
                    .store(in: &activityCancellables)
                s.$children
                    .dropFirst()
                    .sink { [weak self] _ in
                        guard let self else { return }
                        self.objectWillChange.send()
                        self.scheduleReArm()
                    }
                    .store(in: &activityCancellables)
                subscribe(s.children)
            }
        }
        subscribe(children)
    }

    /// Compute (or recompute) `isGitRepo`. Idempotent. Call from outside
    /// `View.body` — this runs `git rev-parse`, which is expensive and
    /// must never re-enter the SwiftUI view-graph update.
    public func refreshIsGitRepo() {
        applyIsGitRepo(Worktrees.isGitRepo(cwd))
    }

    /// Publish a precomputed git-repo flag. Used by the rehydrate path
    /// which runs the probe on a background task and hops back to the
    /// main actor to publish.
    public func applyIsGitRepo(_ value: Bool) {
        if value != isGitRepo || !isGitRepoChecked {
            isGitRepo = value
            isGitRepoChecked = true
        }
    }

    /// Compute (or recompute) `localBranches` off the main actor. Mirrors
    /// the `refreshIsGitRepo` discipline: the `git for-each-ref` probe
    /// runs on a detached task; the result is written back via
    /// `applyLocalBranches(_:)` on the main actor. Safe to call from any
    /// actor — never call `Worktrees.localBranches` directly from a view
    /// body (SIGTRAP risk per CLAUDE.md → "Render-cycle safety").
    public func refreshLocalBranches() {
        let cwd = self.cwd
        Task.detached { [weak self] in
            let list = Worktrees.localBranches(repoPath: cwd)
            await MainActor.run { [weak self] in self?.applyLocalBranches(list) }
        }
    }

    /// Publish a precomputed branch list. Idempotent — same shape as
    /// `applyIsGitRepo`. Skips the publish when the new list matches the
    /// cached one AND we've already checked once, to avoid whipping
    /// `@Published` listeners through identical snapshots.
    public func applyLocalBranches(_ value: [String]) {
        if value != localBranches || !localBranchesChecked {
            localBranches = value
            localBranchesChecked = true
        }
    }

    /// Compute (or recompute) `currentBranch` off the main actor. Mirrors
    /// the `refreshLocalBranches` discipline: the `git rev-parse` probe
    /// runs on a detached task; the result is written back via
    /// `applyCurrentBranch(_:)` on the main actor. Detached HEAD
    /// (`Worktrees.currentBranch` returns `nil`) round-trips as `nil` —
    /// the literal string `"HEAD"` is never published.
    /// Re-probe `linkedWorktrees` off the main actor.
    public func refreshLinkedWorktrees() {
        let cwd = self.cwd
        let mainBranch = currentBranch
        let known = Set(worktreeOwners.keys)
        Task.detached { [weak self] in
            // git keeps listing a worktree whose directory was deleted by
            // hand (until `git worktree prune`): not a checkout anymore.
            let list = Worktrees.linkedWorktrees(repoPath: cwd)
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            // Worktrees an agent made with git or Claude Code's own
            // subagents: their owner, read off the branch's reflog.
            let inferred = WorktreeOwnerInference.owners(repoPath: cwd, mainBranch: mainBranch, linked: list, known: known)
            await MainActor.run { [weak self] in
                self?.adoptInferredWorktreeOwners(inferred)
                self?.applyLinkedWorktrees(list)
            }
        }
    }

    public func applyLinkedWorktrees(_ value: [LinkedWorktree]) {
        if value != linkedWorktrees { linkedWorktrees = value }
    }

    public func refreshCurrentBranch() {
        let cwd = self.cwd
        Task.detached { [weak self] in
            let branch = Worktrees.currentBranch(repoPath: cwd)
            await MainActor.run { [weak self] in self?.applyCurrentBranch(branch) }
        }
    }

    /// Publish a precomputed current-branch value. Idempotent — skips the
    /// publish when the new value matches the cached one AND we've already
    /// checked once, to avoid whipping `@Published` listeners through
    /// identical snapshots. `nil` is a meaningful state (detached HEAD)
    /// and is distinguishable from "not yet checked" via
    /// `currentBranchChecked`.
    public func applyCurrentBranch(_ value: String?) {
        if value != currentBranch || !currentBranchChecked {
            currentBranch = value
            currentBranchChecked = true
        }
    }

    public var autoTitle: String {
        let trimmed = cwd.hasSuffix("/") && cwd.count > 1 ? String(cwd.dropLast()) : cwd
        let last = (trimmed as NSString).lastPathComponent
        return last.isEmpty ? "/" : last
    }

    public var displayTitle: String {
        if let t = customTitle, !t.isEmpty { return t }
        return autoTitle
    }

    /// Path to this project's AF_UNIX control socket. Stable for the life of
    /// the project (keyed on the project's UUID, not its cwd, so a project
    /// can be moved/renamed on disk without losing its listener identity).
    ///
    /// NOTE: future "delete project" work should close the listener and
    /// `unlink` this path — see `ControlServer` for the open hook.
    public var controlSocketPath: String {
        ProjectSocketPath.path(for: id)
    }

    public func setCustomTitle(_ t: String?) {
        guard let t else { customTitle = nil; return }
        let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitle = trimmed.isEmpty ? nil : trimmed
    }
}

/// Helpers for per-project AF_UNIX socket paths. Lives in a nonisolated
/// enum so it's callable from any context (including non-main).
public enum ProjectSocketPath {
    /// Directory where every project's socket file lives:
    /// `~/Library/Application Support/<AppName>/sockets/` where
    /// `<AppName>` is `AppSupportNamespace.name` — `Orchestrator` for the
    /// live app, `OrchestratorTest` for the sibling test bundle.
    public static func dir() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.homeDirectoryForCurrentUser
        let d = base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("sockets", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d.path
    }

    /// `<sockets dir>/<first-8-hex>.sock`. Full UUIDs push the path past the
    /// 103-byte AF_UNIX `sun_path` limit when Application Support is deep;
    /// an 8-hex prefix saves 28 bytes and collisions are astronomically rare
    /// at any realistic project count.
    public static func path(for projectID: UUID) -> String {
        let short = projectID.uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8)
        return (dir() as NSString).appendingPathComponent("\(short).sock")
    }

    /// AF_UNIX `sun_path` on Darwin is 104 bytes including the NUL. Bail at
    /// project creation time if the generated path won't fit — don't silently
    /// truncate the path (that would create a socket nobody can reach).
    public static func validate(_ path: String) throws {
        let addr = sockaddr_un()
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let byteCount = path.utf8.count
        guard byteCount < maxLen else {
            throw ProjectSocketPathError.tooLong(path: path, byteCount: byteCount, maxLen: maxLen)
        }
    }
}

/// Ordering modes for the **Projects sidebar** list (PRD_28). Persisted
/// as a raw string on `PersistedStateV5.projectSortMode` so adding /
/// removing cases is decode-safe — an unknown value falls back to
/// `.usage` at the call site.
public enum ProjectSortMode: String, CaseIterable, Equatable {
    /// Most-used projects first — `usageCount` descending, `lastSelectedAt`
    /// descending tie-break, no-usage projects last (PRD_28 TASK_2).
    case usage
    /// Literal `roots` insertion order — newest project last.
    case dateAdded
    /// User-defined order from `projectManualOrder` (PRD_28 TASK_3) —
    /// drag-to-reorder in the sidebar commits this sequence.
    case manual

    /// Default mode for fresh installs and any `state.json` written
    /// before the field existed.
    public static let `default`: ProjectSortMode = .usage

    /// Decode a persisted raw value into a mode, falling back to
    /// `.default` (`.usage`) for `nil` (older `state.json`) or any
    /// unknown / garbage string (a value written by a future build, or
    /// a hand-edited file). This is the single decode rule used at every
    /// `projectSortMode` rehydrate call site — keeping it here makes the
    /// fallback unit-testable without a `TerminalStore`.
    public static func decoded(from raw: String?) -> ProjectSortMode {
        guard let raw, let mode = ProjectSortMode(rawValue: raw) else {
            return .default
        }
        return mode
    }
}

/// Pure-function projection of the **Projects sidebar** ordered list
/// from the store's `roots` array and the active `ProjectSortMode`.
/// No I/O, no `Process` shell-out — safe to read from a SwiftUI view
/// body, mirroring the discipline of the removed `sortedRoots`.
///
/// The `.dateAdded`, `.usage`, and `.manual` branches are all
/// implemented (PRD_28 TASK_1 / TASK_2 / TASK_3).
///
/// `manualOrder` defaults to empty so the `.dateAdded` / `.usage`
/// branches and callers that don't care about Manual mode need not
/// supply it; with an empty `manualOrder` the `.manual` branch's
/// tail-append tolerance returns `roots` unchanged.
@MainActor
public func orderedProjects(
    _ roots: [RootProject],
    sortMode: ProjectSortMode,
    manualOrder: [UUID] = []
) -> [RootProject] {
    switch sortMode {
    case .dateAdded:
        // `roots` is maintained in insertion order by `addRoot` /
        // persistence, so the projection is the identity here.
        return roots
    case .usage:
        // Most-used first: `usageCount` descending, then `lastSelectedAt`
        // descending as the tie-break. Projects with no recorded usage
        // (`usageCount == 0`) sort AFTER any project that has been
        // selected at least once. The original `roots` index is the
        // final tie-break so the sort is fully deterministic (Swift's
        // `sorted` is not guaranteed stable).
        return roots.enumerated()
            .sorted { lhs, rhs in
                let a = lhs.element, b = rhs.element
                if a.usageCount != b.usageCount {
                    return a.usageCount > b.usageCount
                }
                // Equal counts (including the 0/0 no-usage case): newer
                // `lastSelectedAt` first. `nil` sorts last via
                // `.distantPast`.
                let aDate = a.lastSelectedAt ?? .distantPast
                let bDate = b.lastSelectedAt ?? .distantPast
                if aDate != bDate {
                    return aDate > bDate
                }
                // Fully-tied: preserve insertion order.
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    case .manual:
        return manualOrderedProjects(roots, manualOrder: manualOrder)
    }
}

/// Pure projection of `roots` into the user-defined `manualOrder`
/// sequence (PRD_28 TASK_3). No I/O, no `Process` — safe from a view
/// body.
///
/// Tolerates a `manualOrder` out of sync with `roots`:
/// - ids present in `manualOrder` **and** `roots` render first, in
///   `manualOrder` sequence.
/// - ids in `roots` **missing** from `manualOrder` (projects added in
///   another sort mode, or before the first manual reorder) append to
///   the TAIL in `roots` insertion order.
/// - ids in `manualOrder` with **no matching `RootProject`**
///   (since-removed projects) are dropped.
///
/// `manualOrder` is never seeded: the first time Manual mode is entered
/// it is empty, every root is "missing", and the tail-append clause
/// alone reproduces `roots` insertion order.
@MainActor
public func manualOrderedProjects(
    _ roots: [RootProject],
    manualOrder: [UUID]
) -> [RootProject] {
    let byID: [UUID: RootProject] = Dictionary(
        roots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
    )
    var seen = Set<UUID>()
    var ordered: [RootProject] = []
    // Honoured manual sequence — drops stale ids with no matching root.
    for id in manualOrder {
        guard let root = byID[id], seen.insert(id).inserted else { continue }
        ordered.append(root)
    }
    // Tail: roots absent from `manualOrder`, in insertion order.
    for root in roots where !seen.contains(root.id) {
        ordered.append(root)
    }
    return ordered
}

/// Pure maintenance of the manual-order vector when a project is
/// **added** (PRD_28 TASK_3). A project added while Manual mode is
/// active is TOP-INSERTED so it lands at the head of the sidebar.
/// Idempotent: an id already present is moved to the front rather than
/// duplicated.
public func manualOrderInserting(_ id: UUID, into manualOrder: [UUID]) -> [UUID] {
    var next = manualOrder.filter { $0 != id }
    next.insert(id, at: 0)
    return next
}

/// Pure maintenance of the manual-order vector when a project is
/// **removed** (PRD_28 TASK_3) — filters the id out. A no-op when the
/// id was never present.
public func manualOrderRemoving(_ id: UUID, from manualOrder: [UUID]) -> [UUID] {
    manualOrder.filter { $0 != id }
}

/// Pure decision for the **Project usage-count increment** (PRD_28
/// TASK_2). Given the previously-selected root id, the newly-selected
/// root id, and whether this selection is the auto-select that follows
/// `addRoot`, return whether the new project's `usageCount` should be
/// incremented (and `lastSelectedAt` stamped).
///
/// Rules:
/// - A genuine switch to a *different* project counts.
/// - Re-selecting the already-selected project (same id) does NOT count
///   — a no-op set must not inflate the count.
/// - The post-`addRoot` auto-select does NOT count — opening a project
///   is not "using" it; the first deliberate selection is.
/// - Selecting *nothing* (`newSelection == nil`) never counts.
///
/// No I/O, no AppKit — unit-testable in isolation.
public func shouldCountProjectSwitch(
    priorSelection: UUID?,
    newSelection: UUID?,
    isPostAddRoot: Bool
) -> Bool {
    guard let newSelection else { return false }
    if isPostAddRoot { return false }
    return newSelection != priorSelection
}

/// Pure recursive derivation of the **Project activity indicator**
/// (PRD_28 TASK_4): `true` iff any `TerminalSession` anywhere in
/// `sessions` — walked to any depth — has `isRunning == true`.
///
/// No I/O, no `Process` shell-out — a plain read of the in-memory
/// `children` tree, so it is safe to call from a SwiftUI view body and
/// trivially unit-testable without AppKit. Factored as a free function
/// (rather than a `RootProject` computed property) so a synthesized
/// session tree can be passed in directly from tests.
@MainActor
public func anySessionRunning(in sessions: [TerminalSession]) -> Bool {
    for s in sessions {
        if s.isRunning { return true }
        if anySessionRunning(in: s.children) { return true }
    }
    return false
}

/// Result of the **Default-branch readiness** check used by the kanban
/// play-button gating and the **Worktree dispatch** path (PRD_18).
///
/// Three states, exactly as defined in `CONTEXT.md`:
/// - `.ready` — the configured **Project default branch** is present in
///   the supplied `localBranches` cache. Dispatch may proceed.
/// - `.unset` — no value persisted on the `RootProject` (`defaultBranch
///   == nil` or empty after trimming). Play button disabled; tooltip
///   directs the user to the sidebar info pane picker.
/// - `.stale` — a value is persisted but the branch is no longer present
///   locally (deleted, renamed, never fetched). Play button disabled;
///   tooltip says the branch is gone and prompts re-pick. **No
///   auto-fallback** to the git-current branch in either case.
public enum DefaultBranchReadiness: Equatable {
    case ready(branch: String)
    case unset
    case stale(branch: String)
}

/// Pure-function derivation of **Default-branch readiness**. No I/O,
/// no `Process` shell-out; the caller supplies the local-branches cache
/// it already maintains (`RootProject.localBranches` in TASK_2 onwards).
///
/// Empty-string `defaultBranch` is treated as **Unset** — an empty pick
/// is not a meaningful branch name and we'd rather the user re-pick than
/// silently flow `""` into `git checkout`.
public func defaultBranchReadiness(
    defaultBranch: String?,
    localBranches: [String]
) -> DefaultBranchReadiness {
    guard let raw = defaultBranch else { return .unset }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .unset }
    if localBranches.contains(trimmed) {
        return .ready(branch: trimmed)
    }
    return .stale(branch: trimmed)
}

/// Result of the **Default-branch pin** guard used by the Project Settings
/// popover (PRD_26 TASK_7). Encodes the three outcomes of an attempted
/// `defaultBranch` change against the project's outstanding-worktree state:
///
/// - `.allowed` — no outstanding worktrees and the new value differs from
///   the current. Caller may persist the change.
/// - `.allowedNoop` — the new value equals the current. Pin rule is
///   irrelevant; caller may skip the write entirely.
/// - `.refused(blocking:)` — at least one session in `root.children`
///   (recursively) has a non-nil `worktreePath` AND the new value differs.
///   `blocking` lists the offending sessions in preorder-DFS so the UI can
///   name them. Per ADR-0003, refusal is the only honest behaviour here —
///   allowing the change would silently retarget the merge of every live
///   worktree.
///
/// `TerminalSession` is a reference type without `Equatable`; equality on
/// this enum compares the `blocking` list by session `id` so synthesized
/// trees in tests don't need extra conformance.
public enum ChangeDefaultBranchResult: Equatable {
    case allowed
    case allowedNoop
    case refused(blocking: [TerminalSession])

    public static func == (lhs: ChangeDefaultBranchResult, rhs: ChangeDefaultBranchResult) -> Bool {
        switch (lhs, rhs) {
        case (.allowed, .allowed), (.allowedNoop, .allowedNoop):
            return true
        case let (.refused(a), .refused(b)):
            return a.map(\.id) == b.map(\.id)
        default:
            return false
        }
    }
}

/// Preorder-DFS walk of `root.children` returning every session with a
/// non-nil `worktreePath`. Pure derivation — no I/O, no `Process` shell-out.
/// Used by the **Default-branch pin** guard (PRD_26) to name the worktrees
/// that block a `defaultBranch` change, and by the picker to decide whether
/// to disable its `Set` action.
///
/// Order matters: the UI lists blocking worktrees in the order it walked
/// them, and preorder-DFS matches the visual order of the sidebar's nested
/// session rows.
@MainActor
public func outstandingWorktrees(in root: RootProject) -> [TerminalSession] {
    var out: [TerminalSession] = []
    func walk(_ sessions: [TerminalSession]) {
        for s in sessions {
            if s.worktreePath != nil {
                out.append(s)
            }
            walk(s.children)
        }
    }
    walk(root.children)
    return out
}

/// Human-readable labels for the blocking-worktrees list surfaced in
/// the **Project Settings popover**'s pin-guard refusal banner
/// (PRD_26 TASK_7). Format: `worktree/<branch> (<displayTitle>)` —
/// names the branch (so the user can correlate with `git worktree
/// list`) and the session's title (so they can find the right
/// terminal in the sidebar to clean up). Sessions missing a
/// `worktreeBranch` (shouldn't happen — `outstandingWorktrees`
/// already filters on `worktreePath`) fall through to just the
/// title so the banner is never empty.
///
/// Pure derivation; safe to call from any actor that already holds
/// the sessions on the main actor.
@MainActor
public func blockingWorktreeLabels(_ sessions: [TerminalSession]) -> [String] {
    return sessions.map { session in
        if let branch = session.worktreeBranch, !branch.isEmpty {
            return "\(branch) (\(session.displayTitle))"
        }
        return session.displayTitle
    }
}

/// Pin guard for `defaultBranch` changes (PRD_26, ADR-0003). Pure
/// derivation over the `RootProject` snapshot — caller decides what to do
/// with the result.
///
/// Rule:
/// - If `newValue == root.defaultBranch` → `.allowedNoop` (no-op, the
///   guard is irrelevant; never refuse a no-op even when worktrees exist).
/// - Otherwise, if `outstandingWorktrees(in: root)` is empty → `.allowed`.
/// - Otherwise → `.refused(blocking:)` with the worktree list.
///
/// The `nil` case (clearing the default) is treated like any other value
/// change — refused when worktrees exist, allowed when none do.
@MainActor
public func canChangeDefaultBranch(in root: RootProject, to newValue: String?) -> ChangeDefaultBranchResult {
    if newValue == root.defaultBranch {
        return .allowedNoop
    }
    let blocking = outstandingWorktrees(in: root)
    if blocking.isEmpty {
        return .allowed
    }
    return .refused(blocking: blocking)
}

public enum ProjectSocketPathError: Error, LocalizedError {
    case tooLong(path: String, byteCount: Int, maxLen: Int)

    public var errorDescription: String? {
        switch self {
        case .tooLong(let path, let byteCount, let maxLen):
            return "socket path too long for AF_UNIX (\(byteCount) bytes, max \(maxLen - 1)): \(path)"
        }
    }
}
