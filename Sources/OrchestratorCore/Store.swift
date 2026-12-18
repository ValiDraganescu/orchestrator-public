import AppKit
import Foundation
import OrchestratorShared

public enum SidebarSelection: Hashable {
    case session(UUID)
    case root(UUID)
    case runConfig(RunConfigRef, projectPath: String)
    case promptExtension(projectPath: String)
    // `.subagent` / `.slashCommand` cases removed when the sidebar
    // Subagents and Slash Commands sections were retired. Browse
    // `.claude/agents/<name>.md` and `.claude/skills/<name>/SKILL.md`
    // via the file-tree sidebar instead.

    /// Terminal UUID for this selection, or nil for non-session cases.
    /// Callers that want "what terminal is focused?" use this; they do
    /// NOT get a root id here — roots don't run shells.
    public var sessionID: UUID? {
        if case .session(let id) = self { return id }
        return nil
    }
}

@MainActor
public final class TerminalStore: ObservableObject {
    public init() {
        // Before `load()` resumes any terminal.
        ProcessHygiene.install()
        ReminderStore.shared.attach(hub: PhoneLinkHub.shared)
    }

    /// Top-level project containers. Each owns a subtree of terminals.
    @Published public var roots: [RootProject] = []

    /// The personal assistant's dedicated root — the ⌘4 Assistant tab's
    /// session container. Deliberately NOT in `roots`: the assistant is
    /// not a project and must never surface in the Projects sidebar or
    /// any roots-derived projection. It still reuses all `RootProject`
    /// machinery (UUID-keyed control socket, `ProjectInitializer`,
    /// channel scoping), and the session-lookup chokepoints
    /// (`findSession` / `findRoot` / `rootContaining`) include it so the
    /// control plane treats it like any other project. `nil` until the
    /// user first visits the Assistant tab (`ensureAssistantSession`).
    /// Persisted as the additive `PersistedStateV5.assistantRoot` field.
    @Published public var assistantRoot: RootProject?

    /// The Video tab's root (`VideoHome`), one agent per video. Like
    /// `assistantRoot`: not a project, persisted as the additive
    /// `PersistedStateV5.videoRoot`.
    @Published public var videoRoot: RootProject?

    /// Roots that aren't projects (the Assistant, Video): never in the
    /// Projects sidebar, full control-plane citizens.
    public var appHomeRoots: [RootProject] { [assistantRoot, videoRoot].compactMap { $0 } }

    /// Active ordering mode for the **Projects sidebar** (PRD_28).
    /// Persisted as a raw string on `PersistedStateV5.projectSortMode`
    /// (additive optional, no schema bump). The sidebar's sort menu
    /// writes this; `orderedRoots` reads it.
    @Published public var projectSortMode: ProjectSortMode = .default {
        didSet {
            if oldValue != projectSortMode { scheduleSave() }
        }
    }

    /// User-defined project ordering for the `.manual` sort mode
    /// (PRD_28). Persisted on `PersistedStateV5.projectManualOrder`.
    /// Filled by a later PRD_28 slice — empty until the user reorders.
    @Published public var projectManualOrder: [UUID] = []

    /// Starred projects, in toolbar-strip order (`Store+StarredProjects.swift`).
    /// Persisted on `PersistedStateV5.starredProjects`.
    @Published public internal(set) var starredProjectIDs: [UUID] = []

    /// Store-owned ordered projection of `roots` for the sidebar, derived
    /// from `roots` + the active `projectSortMode`. Pure derivation — no
    /// I/O, no `Process` — safe to read from a SwiftUI view body. The
    /// sidebar renders this instead of `roots` directly.
    public var orderedRoots: [RootProject] {
        orderedProjects(roots, sortMode: projectSortMode, manualOrder: projectManualOrder)
    }

    /// Commit a new manual project ordering after a sidebar drag (PRD_28
    /// TASK_3). `newOrder` is the full sequence of `RootProject` ids the
    /// `.onMove` handler produced. Persisted so the hand-sorted order
    /// survives a relaunch. Only meaningful in `.manual` mode — the
    /// sidebar gates `.onMove` on the active mode, so a drag in `.usage`
    /// / `.dateAdded` never reaches here.
    public func setProjectManualOrder(_ newOrder: [UUID]) {
        guard newOrder != projectManualOrder else { return }
        projectManualOrder = newOrder
        notifyChanged()
        scheduleSave()
    }

    @Published public var selection: SidebarSelection? {
        didSet {
            if case .session(let id) = selection {
                lastSessionID = id
                scheduleSave()
            }
        }
    }

    /// The project the Projects tab shows. Plain stored state: the app's
    /// `AppState.selectRoot` writes it (and schedules the save); persisted
    /// so a relaunch reopens the same project.
    public var selectedProjectID: UUID?

    /// Last terminal session the user selected. Stays set while a PRD,
    /// template, or root is selected so the detail pane can keep the
    /// terminal mounted and avoid reparenting.
    @Published public var lastSessionID: UUID?

    /// Top-level "app" the window is currently showing. The vertical tabs
    /// strip on the left edge writes this; `ContentView` switches its
    /// right-hand area on it. Persisted as a simple raw string in
    /// `state.json` so the user's last choice survives relaunch.
    ///
    /// Default `.projects` matches the pre-tab behaviour exactly — fresh
    /// installs and any `state.json` written before the field existed
    /// land on the project tree.
    @Published public var currentTab: AppTab = .projects {
        didSet {
            if oldValue != currentTab { scheduleSave() }
        }
    }

    /// Non-nil → the sidebar shows the "New worktree" sheet for this root.
    /// Hoisted to the store (instead of being a `@State` on the row) so the
    /// sheet attaches to a stable top-level view. Sheets attached to a
    /// `List` row inside a `DisclosureGroup` re-attach on every body
    /// re-evaluation, which on macOS produced a dismiss→present flicker
    /// when an open `Picker` (NSMenu) was up while the user clicked Cancel.
    @Published public var worktreeSpawnTarget: RootProject?

    /// Non-nil → the sidebar shows the "Merge & Cleanup" sheet for this
    /// session. Hoisted alongside `worktreeSpawnTarget` for the same reason.
    @Published public var worktreeCleanupTarget: WorktreeCleanupTarget?

    /// Non-nil → the sidebar shows the "New run configuration" sheet for
    /// this root. Hoisted to the store (vs. a `@State` on the row) for the
    /// same flicker reason as the worktree sheets — see CLAUDE.md → "Sheet
    /// hoisting".
    @Published public var newRunConfigTarget: RootProject?

    /// Live `RunSession` instances, in start order across all projects.
    /// **Not persisted** — every run dies with the parent PTY on app quit,
    /// matching the existing terminal-session behaviour. Keyed by
    /// `(projectRoot, configName)` via `runSession(forProjectRoot:configName:)`
    /// rather than a dictionary so iteration order is start-deterministic
    /// (the bottom-pane tab strip relies on that).
    @Published public var runs: [RunSession] = []

    /// "Selected terminal id". Roots are NOT terminals, so selecting a
    /// root via `selection = .root(...)` leaves this nil.
    public var selectedID: TerminalSession.ID? {
        get { selection?.sessionID }
        set {
            if let newValue { selection = .session(newValue) }
            else { selection = nil }
        }
    }

    public func selectSidebar(_ s: SidebarSelection) { selection = s }

    // `selectAfterSubagentRemoval` / `selectAfterSlashCommandRemoval`
    // were removed alongside the sidebar Subagents and Slash Commands
    // sections — there is no longer a `.subagent` / `.slashCommand`
    // selection case to clean up after.

    public func selectAfterRunConfigRemoval() {
        if case .runConfig = selection {
            selection = roots.first.map { .root($0.id) }
        }
    }

    private var saveTask: Task<Void, Never>?
    private var isLoaded = false

    // MARK: - state.json filesystem watcher
    //
    // Defensive belt: if `state.json` is rewritten by something other than
    // this `TerminalStore` (a future migration tool, the user editing it by
    // hand, or a second Orchestrator instance racing on the same project),
    // pick up the new shape without a relaunch. In the steady state where
    // this process is the only writer, every save fires the watcher too;
    // `selfWriteSuppressUntil` mutes that feedback loop.
    private var stateWatchSource: (any DispatchSourceFileSystemObject)?
    private var stateWatchFD: Int32 = -1
    private var reloadTask: Task<Void, Never>?

    /// Mirrors Claude Code's `/rename` (and `claude -n`) back into the Team
    /// sidebar. There's no rename hook, but `/rename` writes a `custom-title`
    /// record into the session transcript; this watcher tails it and applies
    /// the latest title. Armed per Claude session when its id is captured
    /// (`setClaudeSessionID`), torn down in `remove(_:)`. Lazily constructed
    /// so the callback can capture `self`.
    /// Channel messages waiting to be typed into an agent's prompt (Grok,
    /// or a Claude running without the channel — see `TypedInbox`).
    public private(set) lazy var typedInbox = TypedInbox(store: self)
    /// Each agent terminal's "Up next" prompts, sent one per finished turn.
    public private(set) lazy var promptQueue = PromptQueueDispatcher(store: self)
    /// `/rename` → sidebar mirror for Grok agents (`summary.json`).
    lazy var grokTitlePoller: GrokTitlePoller = {
        let p = GrokTitlePoller(store: self)
        p.onTitle = { [weak self] terminalID, title in
            self?.applyClaudeRenamedTitle(terminalID: terminalID, title: title)
        }
        return p
    }()
    private lazy var titleWatcher: ClaudeTitleWatcher = {
        let w = ClaudeTitleWatcher()
        w.onTitle = { [weak self] terminalID, title in
            self?.applyClaudeRenamedTitle(terminalID: terminalID, title: title)
        }
        return w
    }()
    /// Save() bumps this 750ms into the future before writing. Any vnode
    /// event observed before this deadline is treated as our own write and
    /// skipped — the in-memory tree is already authoritative.
    private var selfWriteSuppressUntil: Date = .distantPast

    public func load() {
        guard !isLoaded else { return }
        isLoaded = true

        // App-quit hook: kill every running session's process group before
        // AppKit tears the app down. Without this, grandchildren spawned in
        // a session's PTY (e.g. `claude` typed into the shell) survive the
        // parent and leak across launches. SwiftTerm's per-view terminate()
        // only signals the shell pid, not its PGID — see
        // TerminalHostView.terminate() for the per-close fix; this is the
        // app-wide cleanup for the same root cause.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // The OperationQueue.main `queue:` argument guarantees this
            // closure runs on the main thread, but the compiler can't see
            // that through the ObjC selector. `assumeIsolated` asserts
            // main-actor isolation at runtime so we can call into our
            // @MainActor-isolated method without a hop.
            MainActor.assumeIsolated {
                // Order matters: stop run sessions FIRST so their SIGTERMs
                // are delivered before the broader process-group sweep
                // closes their PTYs (which would race the orderly stop).
                self?.stopAllRuns()
                self?.killAllRunningProcessGroups()
                LocalModelServers.shared.stopAll()
            }
        }

        // The local model servers the app starts stop once no running
        // agent terminal uses them.
        LocalModelServers.shared.attach { [weak self] in
            var out: Set<UUID> = []
            func walk(_ list: [TerminalSession]) {
                for s in list {
                    if s.isRunning, s.isClaudeTerminal, s.engine == .claude, LocalModels.named(s.model) != nil { out.insert(s.id) }
                    walk(s.children)
                }
            }
            MainActor.assumeIsolated {
                guard let self else { return }
                for root in self.roots + self.appHomeRoots { walk(root.children) }
            }
            return out
        }

        NotificationCenter.default.addObserver(
            forName: AgentActivityChange.notification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAttentionBadge() }
        }

        let outcome = Persistence.load()
        let state: PersistedState? = {
            switch outcome {
            case .empty:
                return nil
            case .loaded(let s):
                return s
            case .migrated(let s, let from):
                Log.info("Persistence: migrated state.json from v\(from) to v\(Persistence.currentSchemaVersion)")
                // Persist the migrated shape so the file on disk is current
                // on the next launch, even if the user makes no changes
                // this session.
                Persistence.save(s)
                return s
            case .failed(let reason, let backupPath):
                Self.surfaceLoadFailure(reason: reason, backupPath: backupPath)
                return nil
            case .fromFuture(let version, let backupPath):
                Self.surfaceLoadFailure(
                    reason: "state.json was written by a newer build (schemaVersion \(version)). This version of Orchestrator can only read up to v\(Persistence.currentSchemaVersion). Starting empty so your data isn't overwritten.",
                    backupPath: backupPath
                )
                return nil
            }
        }()
        guard let state else { return }
        roots = state.roots.map { Self.rehydrateRoot($0) }
        // Fire onRootAdded so ControlServer opens a listener per rehydrated
        // project. Done after the whole tree is in place so handlers see a
        // consistent snapshot.
        for root in roots { onRootAdded?(root) }
        // Assistant tab: rehydrate the dedicated root (paused, same as
        // project sessions — resume happens on first tab visit). Fired
        // through onRootAdded so the control plane opens its listener.
        if let pAssistant = state.assistantRoot {
            let assistant = Self.rehydrateRoot(pAssistant)
            assistantRoot = assistant
            onRootAdded?(assistant)
        }
        if let pVideo = state.videoRoot {
            let video = Self.rehydrateRoot(pVideo)
            videoRoot = video
            onRootAdded?(video)
        }
        // Probe git-repo status for every rehydrated root in the background.
        // Done OFF the main thread so 8+ rapid `git rev-parse` invocations
        // don't stall the first frame; each call hops back to the main
        // actor only to publish the result. One task per root: a git call
        // that never returns must not leave every later project unprobed.
        for root in roots {
            Task.detached {
                // `cwd` is `@Published` on the @MainActor RootProject, so
                // read it on the main actor before spawning the subprocess.
                let cwd = await MainActor.run { root.cwd }
                let repo = Worktrees.isGitRepo(cwd)
                await MainActor.run { root.applyIsGitRepo(repo) }
                // PRD_18: local-branches cache, same off-main probe +
                // main-actor publish discipline. Gated on `repo` so we
                // don't run `git for-each-ref` against non-repo roots.
                if repo {
                    let branches = Worktrees.localBranches(repoPath: cwd)
                    await MainActor.run { root.applyLocalBranches(branches) }
                    // PRD_26 TASK_5: prime currentBranch alongside
                    // localBranches so the branch-bar reflects the
                    // working tree's HEAD on first appear after a
                    // launch, not only after a manual refresh.
                    let branch = Worktrees.currentBranch(repoPath: cwd)
                    await MainActor.run { root.applyCurrentBranch(branch) }
                    // Worktree picker: linked worktrees with no agent yet.
                    await MainActor.run { root.refreshLinkedWorktrees() }
                }
            }
        }
        if let persistedID = state.selectedID, findSession(persistedID) != nil {
            selectedID = persistedID
            lastSessionID = persistedID
        }
        // Rehydrate the top-level tab. Older state.json files (before this
        // field existed) decode `currentTab == nil` and we keep `.projects`,
        // matching the prior behaviour. An unknown raw string also falls
        // back to `.projects` rather than crashing — same defensive posture
        // as `narrationMode` rehydration above.
        if let raw = state.currentTab, let tab = AppTab(rawValue: raw) {
            currentTab = tab
        }
        // PRD_28: projects-sidebar sort mode. Missing (older file) or an
        // unknown raw string both fall back to `.default` (`.usage`) via
        // `ProjectSortMode.decoded(from:)` — the single decode rule.
        projectSortMode = ProjectSortMode.decoded(from: state.projectSortMode)
        // PRD_28: user-defined manual project order. Missing means "no
        // reorder yet" — leave the vector empty.
        projectManualOrder = state.projectManualOrder ?? []
        starredProjectIDs = state.starredProjects ?? []
        selectedProjectID = state.selectedProjectID
    }

    // MARK: - Reload (watcher path — non-destructive)

    /// Re-read `state.json` and merge it into the in-memory tree by UUID.
    /// Unlike `load()`, this is safe to call repeatedly while the app is
    /// running:
    ///
    /// - Existing `RootProject` instances are kept (by id); only mutable
    ///   fields (`cwd`, `customTitle`) are updated. New roots in the file
    ///   are appended via `addRoot`-equivalent wiring; roots that vanished
    ///   from the file are removed (children terminated).
    /// - Existing `TerminalSession` instances are kept (by id); live
    ///   `view` references — and therefore running PTYs + scrollback —
    ///   survive. Mutable fields (`cwd`, `customTitle`, `kind`,
    ///   `claudeSessionID`, `narrationMode`, worktree triple) are updated.
    ///   Sessions missing from the file are removed via the normal
    ///   `remove(_:)` path (terminates the PTY, cleans up).
    /// - `selectedID` / `lastSessionID` follow the file's `selectedID`
    ///   only when it points at a session we now have; otherwise they're
    ///   cleared to nil if the previous selection went away, or left
    ///   alone if still valid. We never resurrect a stale selection.
    /// - `currentTab` is mirrored from the file as long as the raw value
    ///   decodes; unknown values fall through silently (same posture as
    ///   `load()`).
    ///
    /// On a `.failed` / `.fromFuture` outcome we do NOT clobber the in-memory
    /// tree — `Persistence.load()` already wrote a backup; reloading on top
    /// of an unrecoverable file would just lose more state. The user sees
    /// nothing change.
    public func reload() {
        // Self-write window. Our own `save()` triggers the watcher; reading
        // back the JSON we just wrote is wasted work and would whip the
        // sidebar through a tear-down/build-up cycle for no observable
        // change. Skip cleanly.
        if Date() < selfWriteSuppressUntil { return }

        let outcome = Persistence.load()
        let state: PersistedState
        switch outcome {
        case .empty:
            return
        case .loaded(let s):
            state = s
        case .migrated(let s, let from):
            Log.info("Persistence (reload): migrated state.json from v\(from) to v\(Persistence.currentSchemaVersion)")
            // Echo the migrated shape back to disk so we don't keep
            // re-migrating on every reload.
            Persistence.save(s)
            state = s
        case .failed(let reason, _):
            Log.info("TerminalStore.reload: skipping — Persistence.load failed: \(reason)")
            return
        case .fromFuture(let version, _):
            Log.info("TerminalStore.reload: skipping — state.json schemaVersion \(version) > \(Persistence.currentSchemaVersion)")
            return
        }

        // ---- Roots: diff by UUID --------------------------------------
        var newRoots: [RootProject] = []
        let existingByID: [UUID: RootProject] = Dictionary(roots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seenRootIDs = Set<UUID>()

        for pRoot in state.roots {
            seenRootIDs.insert(pRoot.id)
            if let existing = existingByID[pRoot.id] {
                // Update mutable fields in place; keep the instance so any
                // SwiftUI view bound to it (and any cached state like
                // `isGitRepo`) survives.
                if existing.cwd != pRoot.cwd { existing.cwd = pRoot.cwd }
                if existing.customTitle != pRoot.customTitle { existing.customTitle = pRoot.customTitle }
                // PRD_28: keep usage stats in sync if a second instance
                // (or external tool) bumped them in state.json.
                let mergedUsageCount = pRoot.usageCount ?? 0
                if existing.usageCount != mergedUsageCount { existing.usageCount = mergedUsageCount }
                if existing.lastSelectedAt != pRoot.lastSelectedAt { existing.lastSelectedAt = pRoot.lastSelectedAt }
                if existing.claudeProfileID != pRoot.claudeProfileID { existing.claudeProfileID = pRoot.claudeProfileID }
                let mergedGrok = GrokProfileChoice(persisted: pRoot.grokProfile)
                if existing.grokProfile != mergedGrok { existing.grokProfile = mergedGrok }
                let mergedEnvSets = pRoot.envSets ?? []
                if existing.envSets != mergedEnvSets { existing.envSets = mergedEnvSets }
                if existing.activeEnvSetID != pRoot.activeEnvSetID { existing.activeEnvSetID = pRoot.activeEnvSetID }
                let mergedIntegration = WorkerIntegration(persisted: pRoot.workerIntegration)
                if existing.workerIntegration != mergedIntegration { existing.workerIntegration = mergedIntegration }
                mergeChildren(into: existing, persisted: pRoot.children, projectID: pRoot.id, projectSocketPath: existing.controlSocketPath)
                let mergedColors = pRoot.worktreeColors ?? [:]
                if existing.worktreeColors != mergedColors { existing.worktreeColors = mergedColors }
                let mergedOrder = pRoot.worktreeOrder ?? []
                if existing.worktreeOrder != mergedOrder { existing.worktreeOrder = mergedOrder }
                let mergedOwners = pRoot.worktreeOwners ?? [:]
                if existing.worktreeOwners != mergedOwners { existing.worktreeOwners = mergedOwners }
                let mergedTabOrder = pRoot.sessionTabOrder ?? []
                if existing.sessionTabOrder != mergedTabOrder { existing.sessionTabOrder = mergedTabOrder }
                let mergedFavorites = pRoot.favoriteTabs ?? []
                if existing.favoriteTabs != mergedFavorites { existing.favoriteTabs = mergedFavorites }
                existing.assignMissingWorktreeColors()
                newRoots.append(existing)
            } else {
                // Brand-new root from the file. Build it the same way
                // `load()` does, then wire it like `addRoot` (sans the
                // ProjectInitializer + uniqueness validation — those ran
                // when whoever wrote the file added it).
                let fresh = Self.rehydrateRoot(pRoot)
                newRoots.append(fresh)
                onRootAdded?(fresh)
                // Probe git-repo status on a background task — same as
                // load() does in bulk.
                Task.detached { [weak fresh] in
                    let cwd = await MainActor.run { [weak fresh] in fresh?.cwd }
                    guard let cwd else { return }
                    let repo = Worktrees.isGitRepo(cwd)
                    await MainActor.run { [weak fresh] in fresh?.applyIsGitRepo(repo) }
                    // PRD_18: prime localBranches alongside isGitRepo so
                    // the dispatcher / picker don't re-probe from view
                    // bodies.
                    if repo {
                        let branches = Worktrees.localBranches(repoPath: cwd)
                        await MainActor.run { [weak fresh] in fresh?.applyLocalBranches(branches) }
                        // PRD_26 TASK_5: prime currentBranch alongside
                        // localBranches so a state.json watcher event
                        // that materialises a new root surfaces with
                        // the branch already filled in.
                        let branch = Worktrees.currentBranch(repoPath: cwd)
                        await MainActor.run { [weak fresh] in fresh?.applyCurrentBranch(branch) }
                    }
                }
            }
        }

        // Roots that disappeared from the file: tear them down through the
        // normal removal path so PTYs are terminated and ControlServer
        // closes their socket listeners.
        let droppedRoots = roots.filter { !seenRootIDs.contains($0.id) }
        // Snapshot to avoid mutating `roots` while iterating; `remove(_:)`
        // edits the array.
        for root in droppedRoots { remove(root) }

        // Install the merged ordering — `state.roots` is the source of truth
        // for order on disk.
        roots = newRoots

        // ---- Assistant root (watcher path) ----------------------------
        // Same non-destructive discipline as project roots: keep the live
        // instance (and its running PTY) when ids match, merge mutable
        // fields + children; adopt a file-only assistant; and treat
        // absent-from-disk as steady state when we have a live one (never
        // reap the assistant from a watcher event — the in-memory session
        // is authoritative, matching the external-session posture).
        if let pAssistant = state.assistantRoot {
            if let existing = assistantRoot, existing.id == pAssistant.id {
                if existing.cwd != pAssistant.cwd { existing.cwd = pAssistant.cwd }
                if existing.customTitle != pAssistant.customTitle { existing.customTitle = pAssistant.customTitle }
                if existing.claudeProfileID != pAssistant.claudeProfileID { existing.claudeProfileID = pAssistant.claudeProfileID }
                let mergedGrok = GrokProfileChoice(persisted: pAssistant.grokProfile)
                if existing.grokProfile != mergedGrok { existing.grokProfile = mergedGrok }
                mergeChildren(into: existing, persisted: pAssistant.children, projectID: pAssistant.id, projectSocketPath: existing.controlSocketPath)
            } else if assistantRoot == nil {
                let fresh = Self.rehydrateRoot(pAssistant)
                assistantRoot = fresh
                onRootAdded?(fresh)
            }
            // Mismatched ids (a second instance created a different
            // assistant root): keep ours — two assistants can't both own
            // the tab, and ours has the live PTY.
        }
        // Video: the live root wins; one only on disk is adopted.
        if videoRoot == nil, let pVideo = state.videoRoot {
            let fresh = Self.rehydrateRoot(pVideo)
            videoRoot = fresh
            onRootAdded?(fresh)
        }

        // ---- Selection follow-up --------------------------------------
        // Honor the file's selection only when it resolves to a session we
        // now have. If our current selection went away, clear it.
        if let persistedID = state.selectedID, findSession(persistedID) != nil {
            if selectedID != persistedID {
                selectedID = persistedID
            }
            lastSessionID = persistedID
        } else if let cur = selectedID, findSession(cur) == nil {
            selectedID = nil
        }
        if let sid = lastSessionID, findSession(sid) == nil {
            lastSessionID = nil
        }

        // currentTab mirror — same defensive raw-value handling as load().
        if let raw = state.currentTab, let tab = AppTab(rawValue: raw), tab != currentTab {
            currentTab = tab
        }

        // PRD_28: projects-sidebar sort mode + manual order — mirror the
        // file. Unknown / missing raw values fall back to `.default`
        // (`.usage`) via the shared `decoded(from:)` decode rule.
        let mergedSortMode = ProjectSortMode.decoded(from: state.projectSortMode)
        if mergedSortMode != projectSortMode {
            projectSortMode = mergedSortMode
        }
        let mergedManualOrder = state.projectManualOrder ?? []
        if mergedManualOrder != projectManualOrder {
            projectManualOrder = mergedManualOrder
        }
        let mergedStars = state.starredProjects ?? []
        if mergedStars != starredProjectIDs {
            starredProjectIDs = mergedStars
        }
    }

    /// Recursive merge for a root's session subtree. Preserves in-memory
    /// `TerminalSession` instances by id; updates mutable fields; adds new
    /// sessions; removes vanished ones via the normal `remove(_:)` path so
    /// PTYs are terminated cleanly.
    private func mergeChildren(into parent: RootProject, persisted: [PersistedSession], projectID: UUID, projectSocketPath: String) {
        let existingByID: [UUID: TerminalSession] = Dictionary(parent.children.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newChildren: [TerminalSession] = []
        var seen = Set<UUID>()
        for p in persisted {
            seen.insert(p.id)
            if let s = existingByID[p.id] {
                applyPersistedFields(p, to: s)
                mergeChildren(into: s, persisted: p.children, projectID: projectID, projectSocketPath: projectSocketPath)
                newChildren.append(s)
            } else {
                let fresh = Self.rehydrate(p, projectID: projectID, projectSocketPath: projectSocketPath, parent: nil)
                newChildren.append(fresh)
            }
        }
        // Sessions that disappeared — terminate via the normal path so the
        // PTY is signaled and the Claude config dir cleaned up. `remove(_:)`
        // mutates `parent.children` itself, but we replace the array below
        // so it doesn't matter that we walked a stale snapshot.
        // External (IDE-hosted) sessions are never on disk, so "absent from
        // persisted" is their steady state — carry them through instead of
        // reaping (remove would SIGTERM the live external process).
        for s in parent.children where !seen.contains(s.id) {
            if s.isExternal { newChildren.append(s) } else { remove(s) }
        }
        parent.children = newChildren
        parent.objectWillChange.send()
    }

    /// Same shape as `mergeChildren(into: RootProject, ...)` but for nested
    /// sessions. Kept separate so the parent-pointer plumbing matches
    /// `addChild(of:)`'s semantics rather than the root-level path.
    private func mergeChildren(into parent: TerminalSession, persisted: [PersistedSession], projectID: UUID, projectSocketPath: String) {
        let existingByID: [UUID: TerminalSession] = Dictionary(parent.children.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newChildren: [TerminalSession] = []
        var seen = Set<UUID>()
        for p in persisted {
            seen.insert(p.id)
            if let s = existingByID[p.id] {
                applyPersistedFields(p, to: s)
                mergeChildren(into: s, persisted: p.children, projectID: projectID, projectSocketPath: projectSocketPath)
                newChildren.append(s)
            } else {
                let fresh = Self.rehydrate(p, projectID: projectID, projectSocketPath: projectSocketPath, parent: parent)
                newChildren.append(fresh)
            }
        }
        for s in parent.children where !seen.contains(s.id) {
            // Same external-session carve-out as the root-level merge above.
            if s.isExternal { newChildren.append(s) } else { remove(s) }
        }
        parent.children = newChildren
        parent.objectWillChange.send()
    }

    /// Copy mutable persisted fields onto an existing `TerminalSession`
    /// without disturbing its `view` / `isRunning` / `lastNarratedText` —
    /// those are live runtime state that the file doesn't (and shouldn't)
    /// own. Idempotent: assigns only when the value actually changed so we
    /// don't whip `@Published` listeners for no reason.
    private func applyPersistedFields(_ p: PersistedSession, to s: TerminalSession) {
        if s.customTitle != p.customTitle { s.customTitle = p.customTitle }
        if s.cwd != p.cwd { s.cwd = p.cwd }
        let resolvedKind: SessionKind = {
            if let raw = p.kind, let k = SessionKind(rawValue: raw) { return k }
            return (p.isClaudeTerminal ?? false) ? .claude : .shell
        }()
        if s.kind != resolvedKind { s.kind = resolvedKind }
        if s.claudeSessionID != p.claudeSessionID { s.claudeSessionID = p.claudeSessionID }
        let resolvedMode: NarrationMode = {
            guard let raw = p.narrationMode, let m = NarrationMode(rawValue: raw) else { return .off }
            return m
        }()
        if s.narrationMode != resolvedMode { s.narrationMode = resolvedMode }
        if s.worktreePath != p.worktreePath { s.worktreePath = p.worktreePath }
        if s.worktreeBranch != p.worktreeBranch { s.worktreeBranch = p.worktreeBranch }
        if s.worktreeForkedFrom != p.worktreeForkedFrom { s.worktreeForkedFrom = p.worktreeForkedFrom }
        if s.agent != p.agent { s.agent = p.agent }
        let resolvedEngine = p.engine.flatMap(AgentEngine.init(rawValue:)) ?? .claude
        if s.engine != resolvedEngine { s.engine = resolvedEngine }
        let resolvedEnvSet = EnvSetChoice(persisted: p.envSet)
        if s.envSetChoice != resolvedEnvSet { s.envSetChoice = resolvedEnvSet }
    }

    // MARK: - Filesystem watcher

    /// Begin watching `state.json` for external mutations. Idempotent —
    /// re-calling tears down the previous watch first. Wired from the V1
    /// and V2 `onAppear` hooks after `load()` so the initial tree is
    /// authoritative before any reload fires.
    public func startWatching() {
        stopWatching()
        openStateWatch()
    }

    /// Tear down the watcher. Called from `onDisappear`; also called
    /// internally before reopening the fd after an atomic-rename event.
    public func stopWatching() {
        reloadTask?.cancel()
        reloadTask = nil
        if let source = stateWatchSource {
            source.cancel()
            stateWatchSource = nil
        }
        // The cancel handler closes the fd; reset our copy.
        stateWatchFD = -1
    }

    private func openStateWatch() {
        let path = Persistence.fileURL.path
        // The file may not exist yet (fresh install before the first
        // save). `O_EVTONLY` requires an existing file, so create an empty
        // placeholder — the first `save()` will overwrite it atomically.
        // Done with `O_CREAT | O_EXCL` semantics via FileManager so we
        // don't clobber a state file we just failed to read.
        if !FileManager.default.fileExists(atPath: path) {
            // Don't write content — leave it absent. We'll retry on the
            // next save via a separate codepath; for now no watch.
            return
        }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            Log.info("TerminalStore.openStateWatch: open() failed for \(path), errno=\(errno)")
            return
        }
        // Watch `.delete | .rename` so the atomic write (write tempfile +
        // rename over target) is detected — after a rename our fd points
        // at the old inode and stops receiving `.write` events. The handler
        // re-opens.
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .link, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let events = source.data
            // `.delete | .rename`: the file was swapped out from under us.
            // Reopen against the new inode before scheduling the reload —
            // otherwise we'd miss the second and subsequent saves.
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                self.stopWatching()
                self.scheduleReload()
                // Re-arm against the new file. If it doesn't exist yet
                // (a delete with no following rename), give up; the next
                // save() will see no watcher and we accept that gap —
                // state.json shouldn't be deleted mid-session.
                self.openStateWatch()
            } else {
                self.scheduleReload()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        stateWatchSource = source
        stateWatchFD = fd
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            // 300ms debounce — bigger than 250ms so a save() (which
            // schedules itself 250ms after the triggering mutation) settles
            // before we re-read. Smaller than ~500ms so external edits feel
            // responsive in the sidebar.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.reload()
        }
    }

    /// Modal alert shown when `Persistence.load()` couldn't recover state.
    /// Includes the backup path so the user can copy/paste it into Finder.
    /// Static so it can be called from `load()` without `self` capture
    /// during init-time work.
    private static func surfaceLoadFailure(reason: String, backupPath: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't load Orchestrator state"
        var info = reason
        if let backupPath {
            info += "\n\nA backup of the original file was written to:\n\(backupPath)\n\nUse File → Restore from Backup… to recover."
        }
        info += "\n\nStarting with an empty workspace."
        alert.informativeText = info
        alert.addButton(withTitle: "OK")
        if backupPath != nil {
            alert.addButton(withTitle: "Reveal Backup")
        }
        let response = alert.runModal()
        if response == .alertSecondButtonReturn, let backupPath {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: backupPath)])
        }
    }

    /// Walk the entire session tree and SIGTERM each running session's
    /// PROCESS GROUP (not just the shell pid). Idempotent — safe to call
    /// at app-quit time. Synchronous in spirit; the SIGKILL chaser inside
    /// each `terminate()` is async, but by then we're exiting and the
    /// kernel will reap whatever's still alive.
    public func killAllRunningProcessGroups() {
        func walk(_ list: [TerminalSession]) {
            for s in list {
                if s.isRunning, let view = s.view {
                    view.terminateProcessGroup()
                }
                walk(s.children)
            }
        }
        for root in roots { walk(root.children) }
    }

    // MARK: - Roots

    /// Creates a new `RootProject`. Throws `ProjectSocketPathError.tooLong`
    /// if the project's AF_UNIX socket path would exceed 104 bytes so the
    /// picker can surface the error rather than crashing the app. After the
    /// throw nothing mutates — the root is not appended and no initializer
    /// or hook fires.
    @discardableResult
    public func addRoot(at cwd: String, customTitle: String? = nil) throws -> RootProject {
        let project = RootProject(cwd: cwd, customTitle: customTitle)
        try ProjectSocketPath.validate(project.controlSocketPath)
        roots.append(project)
        ProjectInitializer.initialize(projectRoot: cwd)
        // Probe git-repo status once at add time. Cheap (~50ms) and avoids
        // a `git rev-parse` from inside `RootRow.body` every time the
        // user right-clicks the project.
        project.refreshIsGitRepo()
        // Populate the local-branches cache too (PRD_18). The probe runs
        // off-main inside `refreshLocalBranches`; consumers (worktree
        // dispatcher, default-branch picker) read `localBranches` from
        // view bodies, so they must never call `Worktrees.localBranches`
        // themselves.
        project.refreshLocalBranches()
        // PRD_26: prime the current-branch cache that the branch-bar
        // reads. Same off-main probe / publish-on-main discipline as
        // `refreshLocalBranches`. Without this, the bar would render
        // `detached` until the next refresh trigger.
        project.refreshCurrentBranch()
        // PRD_28 TASK_3: a project added while Manual mode is active is
        // top-inserted into `projectManualOrder` so it lands at the head
        // of the sidebar. In any other mode the id is deliberately left
        // OUT of `projectManualOrder` — `manualOrderedProjects`'s
        // tail-append tolerance then places it last when Manual is next
        // entered, matching insertion-order expectations.
        if projectSortMode == .manual {
            projectManualOrder = manualOrderInserting(project.id, into: projectManualOrder)
        }
        onRootAdded?(project)
        selection = .root(project.id)
        scheduleSave()
        return project
    }

    /// Record a genuine user switch to the project with `rootID` —
    /// bump its `usageCount` and stamp `lastSelectedAt` (PRD_28 TASK_2).
    /// Drives the **By Usage** sort.
    ///
    /// This is the *application* step only; the *decision* of whether a
    /// selection counts as a switch (vs a no-op re-select or the
    /// post-`addRoot` auto-select) lives in the pure
    /// `shouldCountProjectSwitch(...)` function and is taken at the
    /// single selection chokepoint (`AppState.selectRoot`). Callers must
    /// not invoke this for a non-switch.
    ///
    /// Render-cycle-safe: called only from the user-action selection
    /// path, never from a `View.body` (CLAUDE.md "Render-cycle safety").
    public func recordProjectSelection(_ rootID: UUID) {
        guard let root = roots.first(where: { $0.id == rootID }) else { return }
        root.usageCount += 1
        root.lastSelectedAt = Date()
        // `usageCount` / `lastSelectedAt` are `@Published` on the root,
        // but the `orderedRoots` projection is store-computed — nudge
        // store observers so the sidebar re-renders in `.usage` mode.
        notifyChanged()
        scheduleSave()
    }

    // MARK: - Assistant tab: `TerminalStore+Assistant.swift`

    /// Hook for `ControlServer` to open a listener whenever a root is added
    /// (either via the folder picker or at launch-time rehydration). Set by
    /// the app wiring in `OrchestratorApp`.
    public var onRootAdded: ((RootProject) -> Void)?
    /// Hook for `ControlServer` to close a listener when a root is removed.
    public var onRootRemoved: ((UUID) -> Void)?
    /// Called for every terminal `remove(_:)` closes (children included), before it is
    /// detached. Set by the app (`ProjectDocsWiring`: the homework read list goes with it).
    public var onSessionRemoved: ((TerminalSession) -> Void)?
    /// A terminal forked from another (`forkClaudeTeamMember`), before the fork launches:
    /// (source, fork). The homework read list is copied here (`ProjectDocsWiring`).
    public var onSessionForked: ((TerminalSession, TerminalSession) -> Void)?
    /// Shows a file a terminal link names (absolute path, 1-based line) in
    /// the app's file viewer and tree; false = not shown (it then opens in
    /// its default app). Set by the app (`TerminalFileLinkReveal`).
    public var fileLinkHandler: ((TerminalSession, String, Int) -> Bool)?

    /// Terminates every child terminal under this root (recursively), drops
    /// the root, and adjusts selection.
    public func remove(_ root: RootProject) {
        let removedID = root.id
        for child in root.children { remove(child) }
        root.children.removeAll()
        roots.removeAll { $0.id == removedID }
        // PRD_28 TASK_3: drop the closed project from the manual-order
        // vector so it doesn't linger as a stale id. `manualOrderedProjects`
        // already tolerates stale ids defensively, but pruning here keeps
        // the persisted vector honest.
        projectManualOrder = manualOrderRemoving(removedID, from: projectManualOrder)
        starredProjectIDs.removeAll { $0 == removedID }
        onRootRemoved?(removedID)

        switch selection {
        case .root(let id) where id == root.id:
            selection = roots.first.map { .root($0.id) }
        default:
            break
        }
        if let sid = lastSessionID, findSession(sid) == nil {
            lastSessionID = nil
        }
        scheduleSave()
    }

    // MARK: - Display-title uniqueness

    /// Return a `displayTitle` that is unique across every terminal in the
    /// given project. If `proposed` is already unique (or nil), return it;
    /// otherwise bump with `-2`, `-3`, … until it is.
    ///
    /// Unique titles matter because `send_message` / `send_agent_message`
    /// resolve recipients by name — two terminals with the same title would
    /// cause cross-routing between independent PM agents running in the same
    /// project. Enforced at every spawn/rename entry point.
    public func uniqueDisplayTitle(proposed: String?, inProjectID projectID: UUID, excludingSessionID: UUID? = nil) -> String? {
        guard let proposed, !proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return proposed
        }
        guard let root = findRoot(projectID) else { return proposed }
        var existing = Set<String>()
        func walk(_ list: [TerminalSession]) {
            for s in list {
                if s.id != excludingSessionID { existing.insert(s.displayTitle) }
                walk(s.children)
            }
        }
        walk(root.children)
        if !existing.contains(proposed) { return proposed }
        var n = 2
        while existing.contains("\(proposed)-\(n)") { n += 1 }
        return "\(proposed)-\(n)"
    }

    /// Dedupe a new session's `autoTitle` against the project's existing
    /// display titles. Returns a `customTitle` to stamp ONLY when the
    /// auto-derived name would collide. When the autoTitle is already
    /// unique, returns nil so the session keeps a pure autoTitle that
    /// still tracks `cwd` via `title(fromPath:)` as the user `cd`s around.
    private func stampIfNeeded(autoTitle: String, inProjectID projectID: UUID) -> String? {
        guard let unique = uniqueDisplayTitle(proposed: autoTitle, inProjectID: projectID) else { return nil }
        return unique == autoTitle ? nil : unique
    }

    // MARK: - Terminals under an existing terminal

    @discardableResult
    public func addChild(of parent: TerminalSession, autoSelect: Bool = true) -> TerminalSession {
        let autoProposed = (parent.cwd.map { TerminalSession.title(fromPath: $0) }) ?? "shell"
        let stamped = stampIfNeeded(autoTitle: autoProposed, inProjectID: parent.projectID)
        let session = TerminalSession(
            projectID: parent.projectID,
            projectSocketPath: parent.projectSocketPath,
            parent: parent,
            initialCwd: parent.cwd,
            customTitle: stamped
        )
        parent.children.append(session)
        parent.objectWillChange.send()
        wireAndResume(session)
        // UI-initiated creation auto-selects so the user lands in the new
        // terminal. MCP-initiated creation (Claude spawning a worker) passes
        // false so the user's current selection isn't yanked away.
        if autoSelect { selectedID = session.id }
        scheduleSave()
        return session
    }

    @discardableResult
    public func addClaudeChild(of parent: TerminalSession, initialCwd: String? = nil, customTitle: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, engine: AgentEngine = .claude, firstPrompt: String? = nil, launchOptions: ClaudeLaunchOptions = .standard, autoSelect: Bool = true) -> TerminalSession {
        let cwd = initialCwd ?? parent.cwd
        let resolvedTitle: String?
        if let customTitle, !customTitle.isEmpty {
            resolvedTitle = uniqueDisplayTitle(proposed: customTitle, inProjectID: parent.projectID)
        } else {
            let autoProposed = (cwd.map { TerminalSession.title(fromPath: $0) }) ?? "shell"
            resolvedTitle = stampIfNeeded(autoTitle: autoProposed, inProjectID: parent.projectID)
        }
        let session = TerminalSession(
            projectID: parent.projectID,
            projectSocketPath: parent.projectSocketPath,
            parent: parent,
            initialCwd: cwd,
            customTitle: resolvedTitle,
            kind: .claude,
            narrationMode: defaultNarrationMode,
            agent: agent,
            model: model,
            effort: effort,
            engine: engine
        )
        // Before `wireAndResume`: the launch command is built there.
        session.launchOptions = launchOptions
        armFirstPrompt(firstPrompt, on: session)
        parent.children.append(session)
        parent.objectWillChange.send()
        wireAndResume(session)
        if autoSelect { selectedID = session.id }
        scheduleSave()
        return session
    }

    // MARK: - Terminals directly under a root

    /// A terminal whose tree-parent is a `RootProject` has `parent: nil` on
    /// the `TerminalSession` — the root-child relationship is expressed via
    /// membership in `root.children`, not via `TerminalSession.parent`.
    ///
    /// `initialCwd` starts the shell somewhere other than the project root —
    /// the treemap's "Open Terminal Here" passes the clicked folder. It is
    /// applied via `TerminalSession(initialCwd:)` BEFORE `wireAndResume`,
    /// because `Session.resume` starts the shell in `session.cwd`: assigning
    /// `cwd` after resume would leave the shell in the old directory. Mirrors
    /// `addClaudeChild(ofRoot:initialCwd:)`; defaulting to nil keeps every
    /// pre-existing caller unchanged.
    @discardableResult
    public func addChild(
        ofRoot parent: RootProject,
        initialCwd: String? = nil,
        autoSelect: Bool = true
    ) -> TerminalSession {
        let cwd = initialCwd ?? parent.cwd
        let autoProposed = TerminalSession.title(fromPath: cwd)
        let stamped = stampIfNeeded(autoTitle: autoProposed, inProjectID: parent.id)
        let session = TerminalSession(
            projectID: parent.id,
            projectSocketPath: parent.controlSocketPath,
            parent: nil,
            initialCwd: cwd,
            customTitle: stamped
        )
        parent.children.append(session)
        parent.objectWillChange.send()
        wireAndResume(session)
        if autoSelect { selectedID = session.id }
        scheduleSave()
        return session
    }

    /// Spawns a Claude Code terminal rooted in a fresh git worktree of
    /// `parent.cwd`. Throws on any git/IO failure so the UI can present the
    /// error in a sheet rather than silently leaving an orphan terminal.
    ///
    /// Steps:
    ///   1. `git worktree add` under `<parent>/<projectName>-worktrees/<slug>/`
    ///   2. `ProjectInitializer.initialize` against the worktree path (the
    ///      worktree shares `.git/` with the project, but `.claude/` and
    ///      `.orchestrator/` live in the working tree and need to be
    ///      present). The MCP server needs nothing on disk: it rides on
    ///      `--mcp-config` and the inherited `ORCHESTRATOR_SOCKET`.
    ///   3. Detect a Node.js package manager and set a `<pm> install` prefix
    ///      so install streams into the visible PTY before Claude boots —
    ///      otherwise `node_modules/` would be empty in a fresh worktree
    ///      and any tooling Claude reaches for (lint, type-check, run, test)
    ///      would fail until install ran.
    ///   4. Construct the Claude terminal rooted at the worktree path with
    ///      worktreePath / worktreeBranch stamped, and the install prefix
    ///      set BEFORE resume so `scheduleClaudeStartup` chains it in.
    @discardableResult
    public func addWorktreeClaudeChild(
        ofRoot parent: RootProject,
        hint: String? = nil,
        base: String,
        customTitle: String? = nil,
        agent: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        engine: AgentEngine = .claude,
        exactName: Bool = false,
        launchOptions: ClaudeLaunchOptions = .standard,
        autoSelect: Bool = true
    ) throws -> TerminalSession {
        let created = try Worktrees.create(repoPath: parent.cwd, hint: hint, base: base, exactName: exactName)
        // Seed the new working tree so the spawned Claude sees the same
        // hooks + skills as the main checkout. `.claude/` lives in the
        // working tree and won't exist on a fresh worktree if the user
        // hasn't committed it.
        ProjectInitializer.initialize(projectRoot: created.path)
        ProjectInitializer.mirrorLocalClaudeFiles(from: parent.cwd, into: created.path)

        let proposed = customTitle.flatMap { $0.isEmpty ? nil : $0 }
            ?? "wt:\(created.branch.split(separator: "/").last.map(String.init) ?? created.branch)"
        let resolvedTitle = uniqueDisplayTitle(proposed: proposed, inProjectID: parent.id)
        let session = TerminalSession(
            projectID: parent.id,
            projectSocketPath: parent.controlSocketPath,
            parent: nil,
            initialCwd: created.path,
            customTitle: resolvedTitle,
            kind: .claude,
            narrationMode: defaultNarrationMode,
            worktreePath: created.path,
            worktreeBranch: created.branch,
            worktreeForkedFrom: created.base,
            agent: agent,
            model: model,
            effort: effort,
            engine: engine
        )
        // Set the install prefix BEFORE `wireAndResume` — that call fires
        // `scheduleClaudeStartup` synchronously, which reads the prefix to
        // build the chained launch command.
        if let pm = Worktrees.detectNodePackageManager(repoPath: created.path) {
            session.startupCommandPrefix = pm.installCommand
        }
        // Before `wireAndResume`: the launch command is built there.
        session.launchOptions = launchOptions
        parent.children.append(session)
        parent.assignMissingWorktreeColors()
        parent.objectWillChange.send()
        wireAndResume(session)
        if autoSelect { selectedID = session.id }
        // PRD_18: a freshly-created worktree forks a new branch
        // (`worktree/<slug>-<short>`), so the parent project's
        // local-branches list now has one more entry. Refresh after
        // resume so consumers (default-branch picker, dispatcher
        // gating) see it without waiting for the next app launch.
        parent.refreshLocalBranches()
        parent.refreshLinkedWorktrees()
        scheduleSave()
        return session
    }

    /// Spawn a Claude agent inside an existing linked worktree of `parent`
    /// (the Team "+" while the sidebar is scoped to that worktree). Stamps
    /// the worktree identity so the agent groups under it.
    @discardableResult
    public func addClaudeChild(ofRoot parent: RootProject, inWorktree path: String, branch: String?, customTitle: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, engine: AgentEngine = .claude, firstPrompt: String? = nil, startupCommandPrefix: String? = nil, launchOptions: ClaudeLaunchOptions = .standard, autoSelect: Bool = true) -> TerminalSession {
        let session = addClaudeChild(ofRoot: parent, initialCwd: path, customTitle: customTitle, agent: agent, model: model, effort: effort, engine: engine, firstPrompt: firstPrompt, startupCommandPrefix: startupCommandPrefix, launchOptions: launchOptions, autoSelect: autoSelect)
        session.worktreePath = path
        session.worktreeBranch = branch
        parent.assignMissingWorktreeColors()
        scheduleSave()
        return session
    }

    @discardableResult
    /// `startupCommandPrefix` (e.g. `pnpm install`) is chained before the
    /// agent's launch command — set here, before `wireAndResume`, because
    /// `scheduleClaudeStartup` reads it synchronously on resume. The PR
    /// reviewer uses it the way `addWorktreeClaudeChild` does for a fresh
    /// worktree without `node_modules/`.
    public func addClaudeChild(ofRoot parent: RootProject, initialCwd: String? = nil, customTitle: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, engine: AgentEngine = .claude, firstPrompt: String? = nil, startupCommandPrefix: String? = nil, launchOptions: ClaudeLaunchOptions = .standard, autoSelect: Bool = true) -> TerminalSession {
        let cwd = initialCwd ?? parent.cwd
        let resolvedTitle: String?
        if let customTitle, !customTitle.isEmpty {
            resolvedTitle = uniqueDisplayTitle(proposed: customTitle, inProjectID: parent.id)
        } else {
            let autoProposed = TerminalSession.title(fromPath: cwd)
            resolvedTitle = stampIfNeeded(autoTitle: autoProposed, inProjectID: parent.id)
        }
        let session = TerminalSession(
            projectID: parent.id,
            projectSocketPath: parent.controlSocketPath,
            parent: nil,
            initialCwd: cwd,
            customTitle: resolvedTitle,
            kind: .claude,
            narrationMode: defaultNarrationMode,
            agent: agent,
            model: model,
            effort: effort,
            engine: engine
        )
        if let startupCommandPrefix, !startupCommandPrefix.isEmpty {
            session.startupCommandPrefix = startupCommandPrefix
        }
        // Before `wireAndResume`: the launch command is built there.
        session.launchOptions = launchOptions
        armFirstPrompt(firstPrompt, on: session)
        parent.children.append(session)
        parent.objectWillChange.send()
        wireAndResume(session)
        if autoSelect { selectedID = session.id }
        scheduleSave()
        return session
    }

    /// Register an externally-hosted Claude team member (e.g. an IntelliJ
    /// terminal tab running `orc adopt`). Mirrors `addClaudeChild(ofRoot:)`
    /// minus everything PTY: no `wireAndResume` (the host owns the process),
    /// no auto-select, and no `scheduleSave` — external sessions are
    /// filtered out of persistence entirely (`serialize`/`serializeRoot`),
    /// so there is nothing to save. Lifecycle: reaped by
    /// `ControlServer.cleanup` when the last channel subscriber
    /// disconnects, or killed via `terminate()` (SIGTERM to `pid`).
    @discardableResult
    public func addExternalClaudeChild(ofRoot parent: RootProject, initialCwd: String? = nil, customTitle: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, pid: Int32) -> TerminalSession {
        let cwd = initialCwd ?? parent.cwd
        let resolvedTitle: String?
        if let customTitle, !customTitle.isEmpty {
            resolvedTitle = uniqueDisplayTitle(proposed: customTitle, inProjectID: parent.id)
        } else {
            let autoProposed = TerminalSession.title(fromPath: cwd)
            resolvedTitle = stampIfNeeded(autoTitle: autoProposed, inProjectID: parent.id)
        }
        let session = TerminalSession(
            projectID: parent.id,
            projectSocketPath: parent.controlSocketPath,
            parent: nil,
            initialCwd: cwd,
            customTitle: resolvedTitle,
            kind: .claude,
            narrationMode: defaultNarrationMode,
            agent: agent,
            model: model,
            effort: effort
        )
        session.adoptExternal(pid: pid)
        parent.children.append(session)
        parent.objectWillChange.send()
        return session
    }

    /// Fork a Team Claude conversation into a new top-level Team member.
    ///
    /// Spawns a fresh Claude session that boots with `claude --resume
    /// <source.claudeSessionID> --fork-session …`, so Claude Code seeds it
    /// with the source conversation's full history while leaving the source
    /// untouched. The fork is an independent peer from then on (its own new
    /// Claude session id is captured by the SessionStart hook on first boot).
    ///
    /// The fork mirrors the source's spawn parameters: same cwd (required —
    /// `--resume` resolves the transcript under the source's project dir),
    /// the same worktree (so it groups with the source and the picker stays
    /// on that checkout) and the same `--agent` identity. Placed as a new
    /// Team root under the same project (peer of the source), not a child.
    ///
    /// Returns nil when the source has no captured `claudeSessionID` yet —
    /// i.e. its Claude hasn't booted far enough for the SessionStart hook to
    /// fire. The caller should disable the Fork affordance in that case.
    @discardableResult
    public func forkClaudeTeamMember(from source: TerminalSession, autoSelect: Bool = true) -> TerminalSession? {
        guard source.isClaudeTerminal,
              let sourceClaudeID = source.claudeSessionID, !sourceClaudeID.isEmpty,
              let project = findRoot(source.projectID) else {
            return nil
        }
        let cwd = source.cwd ?? source.worktreePath ?? project.cwd
        let baseTitle = source.displayTitle
        let resolvedTitle = uniqueDisplayTitle(proposed: "\(baseTitle) fork", inProjectID: project.id)
        let session = TerminalSession(
            projectID: project.id,
            projectSocketPath: project.controlSocketPath,
            parent: nil,
            initialCwd: cwd,
            customTitle: resolvedTitle,
            kind: .claude,
            narrationMode: defaultNarrationMode,
            worktreePath: source.worktreePath,
            worktreeBranch: source.worktreeBranch,
            worktreeForkedFrom: source.worktreeForkedFrom,
            agent: source.agent,
            model: source.model,
            effort: source.effort,
            engine: source.engine
        )
        // One-shot fork instruction consumed at first spawn (see
        // `Session.scheduleClaudeStartup`). Set BEFORE wireAndResume.
        session.forkFromClaudeSessionID = sourceClaudeID
        // A fork resumes the source's conversation: a Code Mode one only
        // resumes with Code Mode on.
        session.launchOptions = source.launchOptions
        // It carries the source's conversation: its homework check choice and read list too.
        session.homeworkCheck = source.homeworkCheck
        onSessionForked?(source, session)
        project.children.append(session)
        project.objectWillChange.send()
        wireAndResume(session)
        if autoSelect { selectedID = session.id }
        scheduleSave()
        return session
    }

    // MARK: - Mutation

    /// Fold one Claude hook firing into the session's `activity`.
    public func applyAgentState(terminalID: UUID, event: AgentStateEvent) {
        guard let session = findSession(terminalID) else { return }
        // Before `activity` changes: its observers read the text.
        if let text = event.lastAssistantMessage { session.lastTurnText = text }
        let previous = session.activity
        if let next = session.activity.applying(event) { session.activity = next }
        typedInbox.flush(session)
        // After the inbox: channel messages it just typed make the agent
        // busy, so the queue waits for that turn to end.
        promptQueue.agentStateChanged(session, event: event, previous: previous)
    }

    /// Running Claude sessions, across every project, blocked on the user.
    public var agentsNeedingInput: [TerminalSession] {
        var out: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for s in list {
                if s.isRunning && s.activity.needsInput { out.append(s) }
                walk(s.children)
            }
        }
        for root in roots + appHomeRoots { walk(root.children) }
        return out
    }

    /// Dock badge = agents waiting on the user, so a blocked agent is
    /// visible while Orchestrator is in the background.
    private func refreshAttentionBadge() {
        let count = agentsNeedingInput.count
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    public func setClaudeSessionID(terminalID: UUID, claudeSessionID: String) {
        guard let session = findSession(terminalID) else { return }
        session.claudeSessionID = claudeSessionID
        scheduleSave()
        switch session.engine {
        case .claude:
            armTitleWatch(for: session)
        case .grok:
            // Grok has no dialog chain: its SessionStart hook IS the
            // prompt-ready signal (first prompt, queued channel messages).
            session.agentDidStart()
            typedInbox.flush(session)
            grokTitlePoller.watch(session)
        }
    }

    /// Arm the `/rename` → sidebar mirror for this Claude session. Computes
    /// the transcript path from the session's cwd + captured id (Claude Code's
    /// `<config dir>/projects/<encoded-cwd>/<session-id>.jsonl` layout, under
    /// the session's Claude profile) and points
    /// the shared `titleWatcher` at it. No-op for non-Claude sessions or when
    /// the id/cwd aren't available yet.
    private func armTitleWatch(for session: TerminalSession) {
        guard session.isClaudeTerminal, session.engine == .claude,
              let id = session.claudeSessionID, !id.isEmpty,
              let cwd = session.cwd else { return }
        let path = ClaudeHome.transcriptPath(configDir: session.claudeConfigDir, cwd: cwd, sessionID: id)
        titleWatcher.watch(terminalID: session.id, transcriptPath: path)
    }

    /// Apply a title that the user set via Claude's `/rename`. "Claude always
    /// wins": the transcript title unconditionally overwrites the sidebar
    /// `customTitle` (deduped against sibling sessions in the same project so
    /// two rows never collide). No-op when the resolved title already matches.
    func applyClaudeRenamedTitle(terminalID: UUID, title: String) {
        guard let session = findSession(terminalID) else {
            // Session went away between the debounce and now — drop the watch.
            titleWatcher.unwatch(terminalID: terminalID)
            return
        }
        let deduped = uniqueDisplayTitle(
            proposed: title,
            inProjectID: session.projectID,
            excludingSessionID: session.id
        ) ?? title
        guard session.customTitle != deduped else { return }
        session.setCustomTitle(deduped)
        session.objectWillChange.send()
        scheduleSave()
    }

    /// Mutate a terminal's narration mode and persist. Called from the
    /// sidebar picker (frontend) and from tests. No-op when `terminalID`
    /// doesn't resolve. When transitioning to `.off`, any currently
    /// playing utterance is cut immediately (FR-8).
    public func setNarrationMode(terminalID: UUID, mode: NarrationMode) {
        guard let session = findSession(terminalID) else { return }
        let prior = session.narrationMode
        session.narrationMode = mode
        if mode == .off, prior != .off {
            Narrator.stop()
        }
        scheduleSave()
    }

    /// Per-session narration mode lookup — used by the `get_narration_mode`
    /// control command. Unknown session → `.off` (fail-closed).
    public func narrationMode(terminalID: UUID) -> NarrationMode {
        findSession(terminalID)?.narrationMode ?? .off
    }

    /// Record the text most recently narrated for this session, so "Replay
    /// Last Narration" can re-speak it. Called from the `narrate` control
    /// handler. No-op for unknown sessions. Not persisted.
    /// Also calls `objectWillChange.send()` so the Commands scene — which
    /// observes the store via `@ObservedObject` but can't reach individual
    /// sessions — rebuilds its `disabled()` state.
    public func recordNarration(terminalID: UUID, text: String) {
        guard let session = findSession(terminalID) else { return }
        session.lastNarratedText = text
        objectWillChange.send()
    }

    /// True when the currently-selected session has something to replay.
    /// Used by the "Replay Last Narration" menu item's `disabled` binding.
    public var selectedSessionCanReplay: Bool {
        selectedSession()?.lastNarratedText != nil
    }

    /// Re-speak the session's most recently narrated text. No-op when the
    /// session has nothing recorded yet. Does NOT require the session to
    /// still have narration enabled — replay is an explicit user action
    /// and bypasses the mode gate.
    public func replayLastNarration(terminalID: UUID) {
        guard let session = findSession(terminalID), let text = session.lastNarratedText else { return }
        Log.info("replayLastNarration: session=\(terminalID.uuidString.prefix(8)) chars=\(text.count)")
        Narrator.speak(text)
    }

    // MARK: - Global-default narration mode (US-006)

    /// `UserDefaults` key for the global default narration mode applied to
    /// newly-spawned Claude terminals. Absence → `.off`.
    public static let narrationDefaultKey = "narrationModeDefault"

    /// Global default narration mode. Read at Claude-terminal spawn only —
    /// per FR-7, changing this does NOT retroactively mutate existing
    /// sessions.
    public var defaultNarrationMode: NarrationMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.narrationDefaultKey),
                  let mode = NarrationMode(rawValue: raw) else {
                return .off
            }
            return mode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.narrationDefaultKey)
            objectWillChange.send()
        }
    }

    // MARK: - Summariser toggle + threshold
    //
    // `orc agent-stop` decides, per turn, whether to feed the assistant
    // text through the Haiku summariser or narrate it raw. The thresholds
    // live here (GUI-authored UserDefaults) and are handed to `orc` via
    // the existing `get_narration_mode` round-trip — `orc` is a separate
    // process with its own UserDefaults domain and can't read these
    // directly.

    public static let summariseEnabledKey = "narrationSummariseEnabled"
    public static let summaryThresholdKey = "narrationSummaryThreshold"

    /// Default raw-read threshold. Matches the prior hard-coded value in
    /// `ClaudeStop.swift`.
    public static let defaultSummaryThreshold = 200

    /// When true, assistant turns longer than `summaryThreshold` are sent
    /// through the Haiku summariser; when false, they are narrated raw
    /// regardless of length. Default true (prior behaviour).
    public var summariseEnabled: Bool {
        get {
            // `UserDefaults.bool(forKey:)` returns false for unset keys,
            // so we need object-based probing to distinguish absent from
            // explicitly-false.
            if UserDefaults.standard.object(forKey: Self.summariseEnabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.summariseEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.summariseEnabledKey)
            objectWillChange.send()
        }
    }

    /// Character threshold at which a turn flips from raw-read to
    /// summariser. Measured against the *markdown-stripped* length.
    public var summaryThreshold: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: Self.summaryThresholdKey)
            return v > 0 ? v : Self.defaultSummaryThreshold
        }
        set {
            let clamped = max(20, min(2000, newValue))
            UserDefaults.standard.set(clamped, forKey: Self.summaryThresholdKey)
            objectWillChange.send()
        }
    }

    public func remove(_ session: TerminalSession) {
        for child in session.children { remove(child) }
        session.children.removeAll()
        onSessionRemoved?(session)
        titleWatcher.unwatch(terminalID: session.id)
        grokTitlePoller.unwatch(session.id)
        typedInbox.forget(session.id)
        promptQueue.forget(session.id)
        session.terminate()
        session.cleanupClaudeConfigDir()

        if let parent = session.parent {
            parent.children.removeAll { $0.id == session.id }
            parent.objectWillChange.send()
        } else {
            // TerminalSession.parent == nil either because it's a direct
            // child of a root (the common case post-refactor) or it's a
            // leaked orphan (shouldn't happen). Search every root.
            var removed = false
            for root in roots {
                if root.children.contains(where: { $0.id == session.id }) {
                    root.children.removeAll { $0.id == session.id }
                    root.objectWillChange.send()
                    removed = true
                    break
                }
            }
            if !removed, let home = appHomeRoots.first(where: { $0.children.contains { $0.id == session.id } }) {
                // The Assistant's session exited
                // (e.g. the user typed `exit`). Drop it; the next visit
                // spawns a fresh one in the same home.
                home.children.removeAll { $0.id == session.id }
                home.objectWillChange.send()
                removed = true
            }
            if !removed {
                Log.info("TerminalStore.remove: no parent/root contains session \(session.id)")
            }
        }

        // A favorite terminal's tab goes with it.
        let tabID = session.id.uuidString
        for root in roots where root.isFavoriteTab(tabID) { root.setFavoriteTab(tabID, false) }
        // So does the tool window it had open (`ProjectNavigation.toolWindows`).
        for root in roots where root.navigation.toolWindows[tabID] != nil { root.navigation.toolWindows[tabID] = nil }
        if selectedID == session.id {
            selectedID = nil
        }
        if lastSessionID == session.id {
            lastSessionID = nil
        }
        scheduleSave()
    }

    public func selectedSession() -> TerminalSession? {
        guard let id = selectedID, let s = findSession(id) else { return nil }
        if !s.isRunning {
            // Defer to the next runloop tick so we never mutate state
            // from within a SwiftUI render/layout pass.
            Task { @MainActor [weak self] in self?.wireAndResume(s) }
        }
        return s
    }

    /// Returns the last session the user selected, even if a PRD / root is
    /// currently selected. Lets the detail pane keep the terminal mounted
    /// while another view is shown on top.
    public func activeSession() -> TerminalSession? {
        guard let id = lastSessionID ?? selectedID, let s = findSession(id) else { return nil }
        if !s.isRunning {
            Task { @MainActor [weak self] in self?.wireAndResume(s) }
        }
        return s
    }

    /// ⌘T semantics (Phase 2): spawn a child terminal under the "selected
    /// group". The group is the nearest ancestor that can own a terminal —
    /// a session, a root, or a sensible fallback.
    public func newTerminalInSelectedGroup() {
        switch selection {
        case .session(let id):
            if let s = findSession(id) {
                addChild(of: s)
            }
        case .root(let id):
            if let r = findRoot(id) {
                addChild(ofRoot: r)
            }
        case .runConfig, .promptExtension:
            // Fall back to the last selected terminal's root, if any.
            if let sid = lastSessionID, let s = findSession(sid) {
                addChild(of: s)
            } else if let root = roots.first {
                addChild(ofRoot: root)
            }
        case .none:
            if let root = roots.first {
                addChild(ofRoot: root)
            }
            // If no roots exist, no-op silently — user must pick a folder first.
        }
    }

    // MARK: - Lookup

    /// Entry-point terminal lookup across all roots. Returns nil if the id
    /// belongs to a root (roots are `RootProject`, not `TerminalSession`).
    public func findSession(_ id: UUID) -> TerminalSession? {
        for root in roots {
            if let hit = find(id, in: root.children) { return hit }
        }
        for home in appHomeRoots {
            if let hit = find(id, in: home.children) { return hit }
        }
        return nil
    }

    public func findRoot(_ id: UUID) -> RootProject? {
        if let home = appHomeRoots.first(where: { $0.id == id }) { return home }
        return roots.first { $0.id == id }
    }

    // MARK: - Claude profiles

    /// `CLAUDE_CONFIG_DIR` for Claudes launched in this project — in-app
    /// spawns (`wireAndResume`) and `orc adopt` alike. nil = master `~/.claude`.
    public func claudeConfigDir(forProjectID id: UUID) -> String? {
        ClaudeProfileStore.shared.configDir(for: findRoot(id)?.claudeProfileID)
    }

    /// Assign a profile (nil = master `~/.claude`). Affects the next spawn
    /// only; running Claudes keep their account.
    public func setClaudeProfile(_ profileID: UUID?, for root: RootProject) {
        guard root.claudeProfileID != profileID else { return }
        root.claudeProfileID = profileID
        scheduleSave()
    }

    /// Projects that use `profileID`, the Assistant included.
    public func projects(usingClaudeProfile profileID: UUID) -> [RootProject] {
        (roots + appHomeRoots).filter { $0.claudeProfileID == profileID }
    }

    /// Move every project on `profileID` back to the master dir — run
    /// before the profile is deleted.
    public func clearClaudeProfile(_ profileID: UUID) {
        for root in projects(usingClaudeProfile: profileID) { root.claudeProfileID = nil }
        scheduleSave()
    }

    /// Root that contains the given terminal id (searches each root's subtree).
    public func rootContaining(_ sessionID: UUID) -> RootProject? {
        for root in roots where find(sessionID, in: root.children) != nil {
            return root
        }
        return appHomeRoots.first { find(sessionID, in: $0.children) != nil }
    }

    /// Best-effort resolution of "the currently-selected project". Handles all
    /// four SidebarSelection cases so callers (e.g. File > Re-initialize
    /// Project) can target the root the user is working in, not just the one
    /// they have literally clicked.
    public func selectedRoot() -> RootProject? {
        switch selection {
        case .root(let id):
            return findRoot(id)
        case .session(let id):
            return rootContaining(id)
        case .runConfig(_, let projectPath), .promptExtension(let projectPath):
            return roots.first { $0.cwd == projectPath }
        case .none:
            if let sid = lastSessionID {
                return rootContaining(sid)
            }
            return nil
        }
    }

    // MARK: - Runs (Phase A foundations — UI / control / MCP land in Phase B+C)

    /// O(n) lookup over `runs`. Project root + config name + checkout
    /// identify a run: the same config in two projects, or in the main
    /// checkout and a worktree, gets one RunSession each. `checkout` is a
    /// linked worktree's root (nil = main checkout). Returns nil for a
    /// config that's never been started there.
    public func runSession(forProjectRoot projectRoot: String, configName: String, checkout: String? = nil) -> RunSession? {
        let checkout = checkout.map(WorktreeTeamGrouping.normalize)
        return runs.first { $0.projectRoot == projectRoot && $0.configName == configName && $0.checkoutPath == checkout }
    }

    /// Every checkout's run of one config (the sidebar flags the ones live
    /// outside the picked worktree).
    public func runSessions(forProjectRoot projectRoot: String, configName: String) -> [RunSession] {
        runs.filter { $0.projectRoot == projectRoot && $0.configName == configName }
    }

    /// Look up the root `RootProject` whose `cwd` matches `projectRoot`. The
    /// run APIs key on the cwd string (because the MCP / control surface
    /// addresses runs by project path) rather than the root's UUID. Returns
    /// nil if no root is open for that path.
    private func rootForProjectRoot(_ projectRoot: String) -> RootProject? {
        roots.first { $0.cwd == projectRoot }
    }

    /// Start (or re-start) a run. Behaviour matrix:
    /// - No existing RunSession → create one, spawn it.
    /// - Existing RunSession with `.idle` / `.exitedZero` → re-spawn in place.
    /// - Existing RunSession with `.starting` / `.running` → no-op. Restart is
    ///   a separate explicit action (`restartRun`) and surfaces an alert in
    ///   the UI per US-003.
    /// - Existing RunSession with `.exitedNonZero` → re-spawn (clearing the
    ///   failure-sticky state per US-004).
    ///
    /// Throws `RunConfigError.notFound` if no root is open for `projectRoot`
    /// — defensive; the caller's enclosing scope should guarantee it but the
    /// MCP surface will eventually call this for an arbitrary path.
    ///
    /// `remember`: the run becomes the project's default in the Runs
    /// dropdown (`ProjectNavigation.lastRun`). False for an agent's start
    /// (MCP), so only the operator's own starts move the default.
    @discardableResult
    public func startRun(projectRoot: String, config: RunConfig, checkout: String? = nil,
                         remember: Bool = true) throws -> RunSession {
        guard let root = rootForProjectRoot(projectRoot) else {
            throw RunConfigError.notFound(projectRoot)
        }
        if remember, root.navigation.lastRun != config.name {
            root.rememberRun(config.name)
            scheduleSave()
        }
        let existing = runSession(forProjectRoot: projectRoot, configName: config.name, checkout: checkout)
        let run = existing ?? RunSession(
            projectID: root.id,
            projectRoot: projectRoot,
            projectSocketPath: root.controlSocketPath,
            configName: config.name,
            checkoutPath: checkout.map(WorktreeTeamGrouping.normalize)
        )
        if existing == nil {
            // Weak back-ref so RunSession's exit-zero cleanup can self-evict
            // from `runs`. Weak, so the store deallocating still tears the
            // run down without an artificial cycle.
            run.store = self
            runs.append(run)
        }
        switch run.status {
        case .starting, .running:
            // Idempotent: the caller already has a live run; the UI's
            // intent is "make sure this is running" rather than "force
            // restart". Restart is its own button.
            return run
        case .idle, .exitedZero, .exitedNonZero:
            run.spawn(config: config)
        }
        return run
    }

    /// SIGTERM a running run. No-op when idle / exited. The grace + SIGKILL
    /// chaser is wired in `TerminalHostView.terminateProcessGroup`.
    public func stopRun(projectRoot: String, configName: String, checkout: String? = nil) {
        guard let run = runSession(forProjectRoot: projectRoot, configName: configName, checkout: checkout) else { return }
        run.stop()
    }

    /// Restart a run: stop (if running), wait for exit (up to 3s), respawn
    /// the same RunSession with the supplied config. No confirmation: a
    /// restart is what the button says.
    public func restartRun(projectRoot: String, config: RunConfig, checkout: String? = nil) {
        guard let run = runSession(forProjectRoot: projectRoot, configName: config.name, checkout: checkout) else {
            // Nothing live to restart → just start fresh.
            _ = try? startRun(projectRoot: projectRoot, config: config, checkout: checkout)
            return
        }
        if let root = rootForProjectRoot(projectRoot), root.navigation.lastRun != config.name {
            root.rememberRun(config.name)
            scheduleSave()
        }
        run.restart(config: config)
    }

    /// Drop a failure-sticky run (or tear down any leftover state for an
    /// exited run). Idempotent.
    public func dismissRun(projectRoot: String, configName: String, checkout: String? = nil) {
        guard let run = runSession(forProjectRoot: projectRoot, configName: configName, checkout: checkout) else { return }
        run.dismiss()
        runs.removeAll { $0 === run }
    }

    /// The runs executing in the worktree at `path`.
    private func runs(inWorktree path: String, of root: RootProject) -> [RunSession] {
        let key = WorktreeTeamGrouping.normalize(path)
        return runs.filter { $0.projectID == root.id && $0.checkoutPath == key }
    }

    /// Stop and drop every run executing in the worktree at `path`.
    public func dismissRuns(inWorktree path: String, of root: RootProject) {
        let gone = runs(inWorktree: path, of: root)
        guard !gone.isEmpty else { return }
        for run in gone { run.dismiss() }
        runs.removeAll { run in gone.contains { $0 === run } }
    }

    /// The processes of every terminal and run working in the worktree at
    /// `path`, to wait for once they are told to stop.
    public func processes(inWorktree path: String, of root: RootProject) -> Set<pid_t> {
        var shells: [pid_t] = []
        var adopted: Set<pid_t> = []
        func walk(_ session: TerminalSession) {
            // Only the adopted process itself is signalled, not its tree.
            if let pid = session.externalHostPid { adopted.insert(pid) }
            if session.isRunning, let pid = session.view?.process?.shellPid { shells.append(pid) }
            session.children.forEach(walk)
        }
        root.sessions(inWorktree: path).forEach(walk)
        shells += runs(inWorktree: path, of: root).compactMap { run in
            guard let session = run.session, session.isRunning else { return nil }
            return session.view?.process?.shellPid
        }
        return ProcessTree.pids(under: shells).union(adopted)
    }

    /// Drop a specific RunSession from `runs`. Called by `RunSession`'s
    /// exit-zero cleanup path (via the weak back-ref) so a cleanly exited
    /// run is fully evicted instead of lingering as an `.idle` zombie that
    /// would defeat the next `startRun`'s "create new RunSession" branch.
    /// Idempotent — no-op if the run is already gone (e.g. dismissRun beat
    /// the timer).
    public func removeRun(_ run: RunSession) {
        runs.removeAll { $0 === run }
    }

    /// SIGTERM every live run. Called from the app-quit observer in
    /// `load()` before `killAllRunningProcessGroups` so the runs' graceful
    /// stop window is honored.
    public func stopAllRuns() {
        for run in runs {
            run.stop()
        }
    }

    // MARK: - Persistence

    /// Force a sidebar re-render. Needed when a change on a child object
    /// (e.g. `RootProject.customTitle`) affects a store-computed projection
    /// like `orderedRoots` — child `@Published` mutations alone don't
    /// notify SwiftUI views that observe the store.
    public func notifyChanged() {
        objectWillChange.send()
    }

    public func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            PerfTrace.measure("store.save") { self.save() }
        }
    }

    private func save() {
        let state = PersistedState(
            schemaVersion: Persistence.currentSchemaVersion,
            selectedID: selectedID,
            roots: roots.map(Self.serializeRoot),
            currentTab: currentTab.rawValue,
            // PRD_28: persist the projects-sidebar sort mode so the
            // user's pick survives relaunch.
            projectSortMode: projectSortMode.rawValue,
            // Flip to nil on disk when empty so the additive-optional
            // contract on `PersistedStateV5.projectManualOrder` holds.
            projectManualOrder: projectManualOrder.isEmpty ? nil : projectManualOrder,
            assistantRoot: assistantRoot.map(Self.serializeRoot),
            selectedProjectID: selectedProjectID,
            starredProjects: starredProjectIDs.isEmpty ? nil : starredProjectIDs,
            videoRoot: videoRoot.map(Self.serializeRoot)
        )
        // Mute the watcher's reload for the next ~750ms — the atomic
        // rename plus the watcher's own 300ms debounce should both settle
        // inside this window. Reading back JSON we just emitted is wasted
        // work and would whip `@Published` listeners for an identical
        // snapshot.
        selfWriteSuppressUntil = Date().addingTimeInterval(0.75)
        Persistence.save(state)
    }

    // MARK: - Internals

    private func find(_ id: TerminalSession.ID, in list: [TerminalSession]) -> TerminalSession? {
        for s in list {
            if s.id == id { return s }
            if let hit = find(id, in: s.children) { return hit }
        }
        return nil
    }

    /// Resume a session that rehydrated paused (after an app relaunch)
    /// in place, without selecting it: a fresh process in its persisted
    /// cwd, wired exactly like a selected one. `firstPrompt` is typed once
    /// the agent is ready, the same way a spawn's first prompt is. No-op
    /// when the session is already running or externally hosted.
    public func resumeIfPaused(_ session: TerminalSession, firstPrompt: String? = nil) {
        guard !session.isRunning, !session.isExternal else { return }
        armFirstPrompt(firstPrompt, on: session)
        wireAndResume(session)
    }

    func wireAndResume(_ session: TerminalSession) {
        // The project's Claude and Grok profiles, resolved at spawn time.
        session.claudeConfigDir = claudeConfigDir(forProjectID: session.projectID)
        session.grokHome = grokHome(forProjectID: session.projectID)
        // The terminal's env set: its own once stamped, else the project's
        // active one (stamped now, so a later switch leaves it alone).
        session.envSetEnvironment = stampEnvSet(on: session)
        armPromptQueueOnReady(session)
        session.resume(
            onCwdChange: { [weak self] _ in self?.scheduleSave() },
            onTerminate: { [weak self, weak session] in
                guard let self, let session else { return }
                Task { @MainActor in self.remove(session) }
            }
        )
        // ⌘-clicked file links open in the file viewer, selected in the
        // project's tree (`fileLinkHandler`); a relative one resolves
        // against the session's cwd, then its checkout.
        session.view?.linkHandler = { [weak self, weak session] link in
            guard let self, let session else { return }
            let projectRoot = session.worktreePath ?? self.findRoot(session.projectID)?.cwd
            TerminalLinkOpener.open(link: link, cwd: session.cwd, projectRoot: projectRoot) { [weak self, weak session] path, line in
                guard let self, let session, let handler = self.fileLinkHandler else { return false }
                return handler(session, path, line)
            }
        }
    }

    private static func rehydrate(_ p: PersistedSession, projectID: UUID, projectSocketPath: String, parent: TerminalSession?) -> TerminalSession {
        let mode: NarrationMode = {
            guard let raw = p.narrationMode, let m = NarrationMode(rawValue: raw) else { return .off }
            return m
        }()
        // Prefer the new `kind` field; fall back to the legacy
        // `isClaudeTerminal` flag for sessions persisted before `kind`
        // existed. Unknown raw strings (e.g. a future case) decode as
        // `.shell` — fail-closed so an unknown kind doesn't accidentally
        // flow into a hidden run-session slot. `.run` never appears on disk
        // since run sessions are not persisted, but if it did, we honor it.
        let resolvedKind: SessionKind = {
            if let raw = p.kind, let k = SessionKind(rawValue: raw) { return k }
            return (p.isClaudeTerminal ?? false) ? .claude : .shell
        }()
        let session = TerminalSession(
            id: p.id,
            projectID: projectID,
            projectSocketPath: projectSocketPath,
            parent: parent,
            initialCwd: p.cwd,
            customTitle: p.customTitle,
            kind: resolvedKind,
            claudeSessionID: p.claudeSessionID,
            narrationMode: mode,
            worktreePath: p.worktreePath,
            worktreeBranch: p.worktreeBranch,
            worktreeForkedFrom: p.worktreeForkedFrom,
            agent: p.agent,
            model: p.model,
            effort: p.effort,
            engine: p.engine.flatMap(AgentEngine.init(rawValue:)) ?? .claude
        )
        session.envSetChoice = EnvSetChoice(persisted: p.envSet)
        session.promptQueue = p.promptQueue ?? []
        session.promptQueuePaused = p.promptQueuePaused ?? false
        session.trackedIssues = p.trackedIssues ?? []
        session.trackedIssueHighWater = max(p.trackedIssueHighWater ?? 0,
                                            session.trackedIssues.map(\.number).max() ?? 0)
        session.launchOptions = p.launchOptions ?? .standard
        session.homeworkCheck = p.homeworkCheck.flatMap(HomeworkCheckOverride.init(rawValue:)) ?? .automatic
        session.children = p.children.map {
            rehydrate($0, projectID: projectID, projectSocketPath: projectSocketPath, parent: session)
        }
        return session
    }

    static func rehydrateRoot(_ p: PersistedRoot) -> RootProject {
        let project = RootProject(
            id: p.id,
            cwd: p.cwd,
            customTitle: p.customTitle,
            defaultBranch: p.defaultBranch,
            // PRD_28: a `nil` on disk (older file) rehydrates to `0`.
            usageCount: p.usageCount ?? 0,
            lastSelectedAt: p.lastSelectedAt,
            claudeProfileID: p.claudeProfileID,
            worktreeColors: p.worktreeColors ?? [:]
        )
        project.navigation = p.navigation ?? ProjectNavigation()
        project.worktreeOrder = p.worktreeOrder ?? []
        project.worktreeOwners = p.worktreeOwners ?? [:]
        project.sessionTabOrder = p.sessionTabOrder ?? []
        project.favoriteTabs = p.favoriteTabs ?? []
        project.grokProfile = GrokProfileChoice(persisted: p.grokProfile)
        project.envSets = p.envSets ?? []
        project.activeEnvSetID = p.activeEnvSetID
        project.workerIntegration = WorkerIntegration(persisted: p.workerIntegration)
        // Terminals directly under a root have TerminalSession.parent = nil —
        // their tree parent is the root, tracked via root.children.
        let socketPath = project.controlSocketPath
        project.children = p.children.map {
            rehydrate($0, projectID: p.id, projectSocketPath: socketPath, parent: nil)
        }
        // Worktrees spawned before colors existed get one on first load.
        project.assignMissingWorktreeColors()
        return project
    }

    private static func serialize(_ session: TerminalSession) -> PersistedSession {
        // Save-side decision (documented on `PersistedSessionV5.kind`):
        // write both `kind` and the legacy `isClaudeTerminal` flag, kept in
        // sync, so a downgraded build can still rehydrate Team correctly.
        // `.run` is hidden from persistence regardless: run sessions die on
        // app quit, so they should never reach this code path — guarded
        // separately in the runs collection (not stored under any root's
        // `children`).
        PersistedSession(
            id: session.id,
            customTitle: session.customTitle,
            cwd: session.cwd,
            // External (IDE-hosted) sessions die with their host tab —
            // never persist them or their subtree slots.
            children: session.children.filter { !$0.isExternal }.map(serialize),
            isClaudeTerminal: session.kind == .claude ? true : nil,
            claudeSessionID: session.claudeSessionID,
            narrationMode: session.narrationMode == .off ? nil : session.narrationMode.rawValue,
            worktreePath: session.worktreePath,
            worktreeBranch: session.worktreeBranch,
            worktreeForkedFrom: session.worktreeForkedFrom,
            kind: session.kind == .shell ? nil : session.kind.rawValue,
            agent: session.agent,
            model: session.model,
            effort: session.effort,
            engine: session.engine == .claude ? nil : session.engine.rawValue,
            envSet: session.envSetChoice?.persisted,
            promptQueue: session.promptQueue.isEmpty ? nil : session.promptQueue,
            promptQueuePaused: session.promptQueuePaused ? true : nil,
            trackedIssues: session.trackedIssues.isEmpty ? nil : session.trackedIssues,
            trackedIssueHighWater: session.trackedIssueHighWater == 0 ? nil : session.trackedIssueHighWater,
            launchOptions: session.launchOptions.isStandard ? nil : session.launchOptions,
            homeworkCheck: session.homeworkCheck == .automatic ? nil : session.homeworkCheck.rawValue
        )
    }

    static func serializeRoot(_ root: RootProject) -> PersistedRoot {
        PersistedRoot(
            id: root.id,
            customTitle: root.customTitle,
            cwd: root.cwd,
            // External (IDE-hosted) sessions are not persisted — see serialize.
            children: root.children.filter { !$0.isExternal }.map(serialize),
            defaultBranch: root.defaultBranch,
            // PRD_28: persist usage stats so **By Usage** sort survives
            // relaunch. `0` / `nil` are written as-is — additive optionals.
            usageCount: root.usageCount,
            lastSelectedAt: root.lastSelectedAt,
            claudeProfileID: root.claudeProfileID,
            worktreeColors: root.liveWorktreeColors.isEmpty ? nil : root.liveWorktreeColors,
            navigation: root.navigation == ProjectNavigation() ? nil : root.navigation,
            grokProfile: root.grokProfile.persisted,
            worktreeOrder: root.worktreeOrder.isEmpty ? nil : root.worktreeOrder,
            envSets: root.envSets.isEmpty ? nil : root.envSets,
            activeEnvSetID: root.activeEnvSetID,
            sessionTabOrder: root.sessionTabOrder.isEmpty ? nil : root.sessionTabOrder,
            worktreeOwners: root.liveWorktreeOwners.isEmpty ? nil : root.liveWorktreeOwners,
            favoriteTabs: root.favoriteTabs.isEmpty ? nil : root.favoriteTabs,
            workerIntegration: root.workerIntegration.persisted
        )
    }

}
