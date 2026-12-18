import AppKit
import Foundation
import OrchestratorShared
import SwiftTerm

/// Per-Claude-terminal narration mode. `off` silences narration; `endOfTurn`
/// only narrates when the assistant finishes its turn (no pending tool_use);
/// `everyStop` narrates at every Stop-hook fire, including mid-tool turns.
public enum NarrationMode: String, Codable, CaseIterable {
    case off
    case endOfTurn
    case everyStop
}

/// Classifies what a `TerminalSession` represents. `.shell` is the default
/// human-driven terminal; `.claude` is an Orchestrator-spawned (or
/// channel-subscribed) Claude Code agent visible under Team; `.run` is a
/// hidden run-configuration process — same PTY infrastructure but excluded
/// from the Terminals and Team sidebar sections, surfaced via its `RunSession`
/// row in the Runs section. Stored in `state.json` as an additive optional
/// (defaults to `.shell` on decode of older rows — see `PersistedSessionV5`).
public enum SessionKind: String, Codable {
    case shell
    case claude
    case run
}

public final class TerminalSession: ObservableObject, Identifiable {
    public let id: UUID
    /// Project this session belongs to — set at spawn from the owning
    /// `RootProject`, immutable thereafter. Per PRD FR-4, this is NOT
    /// derived from `cwd`: a subsequent `cd` into another project's folder
    /// does not change which project a session belongs to.
    public let projectID: UUID
    /// Control socket path for this session's project — injected into the
    /// shell's `ORCHESTRATOR_SOCKET` env var. Immutable; captured at spawn
    /// so we don't need to reach back through the store at start time.
    public let projectSocketPath: String
    @Published public var autoTitle: String
    @Published public var customTitle: String?
    @Published public var cwd: String?
    @Published public var children: [TerminalSession] = []
    @Published public private(set) var isRunning: Bool = false {
        // A dead process can't be waiting on anyone.
        didSet {
            if !isRunning && activity != .none { activity = .none }
            if !isRunning && hasForegroundJob { hasForegroundJob = false }
        }
    }
    /// A plain terminal is running a command (not sitting at its prompt);
    /// `TerminalHostView.foregroundJobHandler`. Not persisted.
    @Published public private(set) var hasForegroundJob = false

    /// Interrupts the command a plain terminal is running (SIGINT, like ⌃C).
    public func interruptForegroundJob() {
        view?.interruptForegroundJob()
    }

    /// What the Claude in this terminal is doing (Team-row badge, dock
    /// badge). Hook-driven via `TerminalStore.applyAgentState`; not
    /// persisted. Every change posts `AgentActivityChange.notification`.
    @Published public var activity: AgentActivity = .none {
        didSet {
            guard activity != oldValue else { return }
            activitySince = Date()
            NotificationCenter.default.post(name: AgentActivityChange.notification, object: id)
        }
    }
    /// When `activity` last changed — "waiting since" in the row tooltip.
    @Published public private(set) var activitySince: Date?
    /// Closing text of the most recent finished turn (Stop hook), shown as
    /// the body of the agent's OS notification.
    @Published public var lastTurnText: String?

    /// Test-only setter for `isRunning`. The production setter is
    /// `private(set)` — `isRunning` only flips inside `resume()` /
    /// `terminate()`, both of which need an AppKit `TerminalHostView`
    /// and a real PTY. Pure unit tests (e.g. the PRD_28 activity-dot
    /// predicate + publish-propagation tests) need to synthesize a
    /// running session without a process; this `internal` hook is
    /// `@testable`-visible and is the ONLY non-production write path.
    func setRunningForTesting(_ value: Bool) {
        isRunning = value
    }

    /// What this session represents — `.shell` / `.claude` / `.run`.
    /// `isClaudeTerminal` is kept as a read-only compatibility shim derived
    /// from this; writers that previously flipped `isClaudeTerminal = true`
    /// set `kind = .claude` directly.
    @Published public var kind: SessionKind = .shell
    /// Compatibility shim — derived from `kind`. Read-only at every callsite
    /// post-refactor; writers mutate `kind` directly.
    public var isClaudeTerminal: Bool { kind == .claude }
    /// An agent another agent spawned (`new_agent_terminal` parents it
    /// under the caller): it answers to that agent, not to the user.
    public var isChildAgent: Bool {
        guard isClaudeTerminal else { return false }
        var ancestor = parent
        while let a = ancestor {
            if a.isClaudeTerminal { return true }
            ancestor = a.parent
        }
        return false
    }
    /// The agent that spawned this one (its nearest Claude ancestor); nil
    /// for an agent the user started.
    public var ownerAgent: TerminalSession? {
        guard isClaudeTerminal else { return nil }
        var ancestor = parent
        while let a = ancestor {
            if a.isClaudeTerminal { return a }
            ancestor = a.parent
        }
        return nil
    }
    /// True for sessions that should show up in the sidebar's Terminals list
    /// (and as child rows under another terminal). `.claude` lives under Team
    /// instead, and `.run` is hidden from both — surfaced via its `RunSession`
    /// row in the Runs section.
    public var isUserVisibleShell: Bool { kind == .shell }
    @Published public var claudeSessionID: String?
    /// Narration mode for this Claude terminal. Non-Claude terminals carry
    /// `.off` and never change it. For Claude terminals, the spawn path
    /// seeds this from `UserDefaults` (key `narrationModeDefault`), and the
    /// sidebar/store may mutate it via `TerminalStore.setNarrationMode`.
    /// Rehydrated from `PersistedSession.narrationMode` on app launch.
    @Published public var narrationMode: NarrationMode = .off
    /// Most recent text spoken for this session — enables "Replay Last
    /// Narration" (⌘⌥R). Ephemeral: not persisted, cleared on app restart.
    /// Updated from `ControlServer.narrate` before handing off to
    /// `Narrator.speak`; the menu command re-speaks it via `Narrator.speak`
    /// (re-synthesising the WAV — no cached playback).
    @Published public var lastNarratedText: String?
    /// Set on a Claude terminal that was spawned via "New Worktree Claude
    /// Code Terminal Here". Non-nil → the sidebar shows a worktree icon and
    /// exposes the "Merge & Cleanup Worktree…" entry. Children inherit the
    /// cwd but NOT this field — only the originator owns the worktree.
    @Published public var worktreePath: String?
    @Published public var worktreeBranch: String?
    /// Branch the worktree was forked from. Cleanup always merges into
    /// this — the cleanup sheet doesn't let the user pick a different
    /// target. Nil on non-worktree Claude terminals.
    @Published public var worktreeForkedFrom: String?
    /// Claude Code subagent identity for this terminal. When non-nil, the
    /// claude spawn passes `--agent <name>` so the boot reads
    /// `<projectRoot>/.claude/agents/<name>.md` and runs the session AS that
    /// subagent: the YAML frontmatter applies (`tools:` whitelist — which
    /// excludes MCP per the Claude Code docs — `model:`, `mcpServers:`) AND
    /// the markdown BODY becomes the session's system prompt verbatim (per the
    /// Claude Code subagent docs: "The body becomes the system prompt").
    /// Nil → plain Claude session (default identity, all tools and MCP).
    ///
    /// Only meaningful on `.claude` kind. Because the body is already the
    /// system prompt at boot, `send_agent_message` does NOT re-send it to a
    /// recipient whose `agent` matches the dispatched role — it ships only the
    /// per-task placeholders (the brief). See
    /// `ControlServer.sendAgentMessage` / `briefOnlyContent`. A plain Claude
    /// recipient (nil `agent`) still gets the full rendered body, since it has
    /// no system-prompt copy. The per-task payload is the only thing that ever
    /// needs to flow over the channel.
    ///
    /// Persisted on `PersistedSessionV5` so an architect terminal spawned
    /// by /orc-pm survives an Orchestrator restart with its identity intact.
    @Published public var agent: String?
    /// Optional Claude model override for this terminal — passed as
    /// `claude --model <id>` at boot (e.g. `"opus"`, `"sonnet"`,
    /// `"claude-opus-4-8"`). Nil → no `--model` flag, so Claude Code uses its
    /// own configured default. Independent of `agent`: a subagent's
    /// frontmatter may also carry a `model:`, but an explicit per-terminal
    /// override set here wins (it's a CLI flag, which Claude Code ranks above
    /// the agent file's model).
    ///
    /// Persisted on `PersistedSessionV5` (additive optional, no schema bump)
    /// so the terminal rehydrates on the same model after an Orchestrator
    /// restart. Only meaningful on `.claude` kind.
    @Published public var model: String?
    /// Optional Claude effort override — passed as `claude --effort <level>`
    /// (`low|medium|high|xhigh|max`). Nil → no flag (the agent file's
    /// `effort:` or Claude Code's default). Persisted additively like `model`.
    @Published public var effort: String?
    /// Code Mode, channels, permission mode and Chrome for a Claude Code
    /// agent (`ClaudeLaunchOptions`), applied on every launch of this
    /// terminal, resumes and forks included (Claude Code resumes a Code
    /// Mode session only with Code Mode on). Persisted as
    /// `PersistedSessionV5.launchOptions`, nil when standard. Grok agents
    /// ignore it.
    @Published public var launchOptions: ClaudeLaunchOptions = .standard
    /// Whose CLI an agent terminal (`.claude` kind) boots: Claude Code or
    /// Grok Build. Persisted (`PersistedSessionV5.engine`). `agent`,
    /// `model` and `effort` mean the same for both; `claudeSessionID`
    /// holds the engine's own session id (Grok's is minted by us, `-s`).
    @Published public var engine: AgentEngine = .claude
    /// The homework check's per-terminal choice (`HomeworkCheck.swift`). Persisted
    /// (`PersistedSessionV5.homeworkCheck`); set with `TerminalStore.setHomeworkCheck`.
    @Published public internal(set) var homeworkCheck: HomeworkCheckOverride = .automatic
    /// `GROK_HOME` of the Grok profile this session runs under (nil =
    /// `~/.grok`). Runtime-only, stamped by the store before each `resume`,
    /// like `claudeConfigDir`.
    public var grokHome: String?
    /// Channel messages waiting in `TypedInbox` to be typed in
    /// (the Team row's tray badge).
    @Published public var queuedMessageCount: Int = 0
    /// "Up next": prompts the user (or another agent, `queue_prompt`) lined
    /// up for this agent, sent one per finished turn by
    /// `PromptQueueDispatcher`. Persisted (`PersistedSessionV5.promptQueue`).
    @Published public internal(set) var promptQueue: [QueuedPrompt] = []
    /// Nothing goes out on its own while paused. Persisted.
    @Published public internal(set) var promptQueuePaused = false
    /// When the head of the queue will be typed (the countdown after a
    /// finished turn); nil = no countdown. Runtime-only.
    @Published public internal(set) var promptQueueSendAt: Date?
    /// Why the head isn't going out at the last turn end; nil = it goes
    /// at the next one. Runtime-only.
    @Published public internal(set) var promptQueueHold: PromptQueueHold?
    /// The "Up next" panel under this terminal is open (UI, runtime-only:
    /// it belongs to this terminal, like its find bar).
    @Published public var promptQueuePanelOpen = false
    /// Bumped to put the caret in the panel's input (View ▸ Up Next).
    @Published public var promptQueueFocusToken = 0
    /// Issues this agent identified and tracks for the operator (the
    /// Issues tool window beside the terminal, the `tracked_issue_*` tools;
    /// `TrackedIssues/CLAUDE.md`). Persisted
    /// (`PersistedSessionV5.trackedIssues`).
    @Published public internal(set) var trackedIssues: [TrackedIssue] = []
    /// The highest issue number ever given in this terminal, so a removed
    /// issue's number is never reused. Persisted.
    public internal(set) var trackedIssueHighWater = 0
    /// Grok only: its prompt accepts input (SessionStart hook seen, or the
    /// 20s fallback). Reset on every spawn by `scheduleGrokStartup`.
    public internal(set) var agentPromptReady = false

    /// `CLAUDE_CONFIG_DIR` of the Claude profile this session's process runs
    /// under (nil = master `~/.claude`). Runtime-only: stamped by the store
    /// from the project's `claudeProfileID` right before each `resume`, so a
    /// profile change applies to the next spawn and never to a live one.
    /// Also where this session's transcript lives (resume + `/rename` watch).
    public var claudeConfigDir: String?
    /// Non-nil marks this session as EXTERNALLY HOSTED: the Claude process
    /// runs in a PTY owned by another app (e.g. an IntelliJ terminal tab)
    /// that joined the team via the `adopt_external_session` control
    /// command (`orc adopt`). The value is the adopting process's pid —
    /// `orc adopt` `exec`s through the login shell into the `claude`
    /// launch command, so the pid is stable and signaling it signals
    /// Claude itself.
    ///
    /// External sessions have no `TerminalHostView` (`resume()` is a
    /// no-op), are never persisted (filtered in `TerminalStore.serialize`),
    /// and are reaped when their last channel subscriber disconnects
    /// (`ControlServer.cleanup`) — i.e. when the hosting tab closes.
    /// `terminate()` SIGTERMs this pid so close_terminal / sidebar Close
    /// still kill the worker even though we don't own its PTY.
    @Published public var externalHostPid: Int32?
    public var isExternal: Bool { externalHostPid != nil }

    /// Shell snippet to chain before `claude` in this session's startup
    /// sequence — used by the worktree spawn path to run `pnpm install`,
    /// `npm install`, etc. before Claude boots so the model sees populated
    /// `node_modules/`. Format: a snippet ending in something the shell can
    /// `&&`-chain, e.g. `pnpm install`. Nil → behave like a normal Claude
    /// terminal (no prefix).
    ///
    /// Not persisted: install only runs on the first spawn after creation.
    /// On rehydrate the fresh shell starts in the worktree dir where
    /// `node_modules/` is presumably already populated, and re-running
    /// install on every app launch would be wrong.
    public var startupCommandPrefix: String?
    /// One-shot "fork from this Claude session" instruction. When non-nil at
    /// spawn time, `scheduleClaudeStartup` launches `claude --resume <id>
    /// --fork-session …` instead of a fresh/normal-resume Claude — Claude Code
    /// then seeds a BRAND-NEW session with the full history of `<id>`, leaving
    /// the source session untouched. Used by the Team section's "Fork" action.
    ///
    /// Not persisted, and deliberately distinct from `claudeSessionID`: the
    /// fork must NOT inherit the source's id (that would append to the
    /// source's transcript). Once the fork boots, its own `SessionStart` hook
    /// captures a fresh id into `claudeSessionID`; on a later Orchestrator
    /// restart the fork rehydrates as an ordinary Claude session resuming its
    /// OWN id, so this field only ever matters for the very first spawn.
    public var forkFromClaudeSessionID: String?
    /// One-shot hook fired the moment Claude's TUI prompt is ready to
    /// receive input — by either the TUI-ready matcher in
    /// `scheduleClaudeStartup` or, if that needle never matches, the 15s
    /// global fallback timer. Fired exactly once, then nil'd.
    ///
    /// Currently unused: the kanban dispatcher (PRD_18 / TASK_7) no longer
    /// arms this — it briefs the spawned worktree PM over the buffered
    /// Channel (`Broker.record`) instead of typing a slash command, which
    /// removes the dispatch dependency on the fragile TUI-ready keystroke
    /// race. The hook is retained as a generic one-shot ready signal for
    /// any future caller; it lives on `Session` (not `TerminalHostView`)
    /// so the host view's matcher stays Claude-agnostic. NOTE: the trust /
    /// dev-channels startup-dialog dismissal (PRD_17) is a separate path —
    /// those matchers `send("\r")` directly and do not touch this hook.
    public var claudeReadyHandler: (() -> Void)?
    weak var parent: TerminalSession?
    public private(set) var view: TerminalHostView?
    fileprivate var processDelegate: SessionProcessDelegate?
    /// Pending startup timers (command feed, fallbacks) — internal so the
    /// Grok startup (`Session+Grok.swift`) shares them.
    var claudeStartupWorkItems: [DispatchWorkItem] = []
    /// Answer the current Claude startup's choice dialogs (folder trust,
    /// Code Mode); disarmed once Claude is past them.
    var claudeStartupDialogs: [ClaudeChoiceDialog] = []

    public var displayTitle: String { customTitle ?? autoTitle }

    public init(id: UUID = UUID(), projectID: UUID, projectSocketPath: String, parent: TerminalSession? = nil, initialCwd: String?, customTitle: String? = nil, kind: SessionKind = .shell, claudeSessionID: String? = nil, narrationMode: NarrationMode = .off, worktreePath: String? = nil, worktreeBranch: String? = nil, worktreeForkedFrom: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, engine: AgentEngine = .claude) {
        self.id = id
        self.projectID = projectID
        self.projectSocketPath = projectSocketPath
        self.parent = parent
        self.cwd = initialCwd
        self.customTitle = customTitle
        self.autoTitle = initialCwd.map(Self.title(fromPath:)) ?? "shell"
        self.kind = kind
        self.claudeSessionID = claudeSessionID
        self.narrationMode = narrationMode
        self.worktreePath = worktreePath
        self.worktreeBranch = worktreeBranch
        self.worktreeForkedFrom = worktreeForkedFrom
        self.agent = agent
        self.model = model
        self.effort = effort
        self.engine = engine
    }

    public func setCustomTitle(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitle = trimmed.isEmpty ? nil : trimmed
    }

    /// Extra environment variables merged on top of `Shell.defaultEnvironment`
    /// at spawn time. Per-key override semantics: a key set here replaces any
    /// value the default block would have set for that key. Used by
    /// `RunSession` to inject a run config's `env` map. Nil → no override.
    public var environmentOverrides: [String: String]?

    /// The env set this terminal runs with (`EnvSetChoice`), stamped by
    /// the store at its first spawn and persisted (`PersistedSessionV5.envSet`).
    /// nil = never spawned. Changed per terminal by
    /// `TerminalStore.switchEnvSet`, which restarts it.
    @Published public var envSetChoice: EnvSetChoice?
    /// That set's variables, resolved by the store right before each
    /// `resume` and handed to the PTY's environment, so values never
    /// appear on a command line. Runtime-only.
    public var envSetEnvironment: [String: String] = [:]

    /// Optional command fed to the PTY once the shell finishes initializing.
    /// We wait for the first PTY output burst (the shell's prompt) rather
    /// than guessing a delay — nvm / pyenv / similar shell-init hooks can
    /// take 300-1000ms to load, and a fixed delay either races them (PATH
    /// not yet set, `vite` / `tsx` not found) or wastes time on fast
    /// shells. Used by `RunSession` to run the config's command verbatim
    /// through the user's login shell. Nil → no command injected, plain
    /// shell.
    public var startupCommand: String?

    /// Optional command run as the PTY's OWN process via `<shell> -lc
    /// "exec <command>"`. Unlike `startupCommand` (typed into a persistent
    /// interactive shell that survives the command), an exec command IS the
    /// PTY process: when it finishes the PTY closes and SwiftTerm reports
    /// the command's real exit code through `onProcessExit`, and
    /// `terminateProcessGroup()` signals the command's own process group.
    ///
    /// This is what `RunSession` uses — a run config must have a working
    /// Stop button and a truthful Running/Exited status, which the
    /// type-into-shell model cannot provide (the shell never exits, so the
    /// run shows "Running" forever and Stop kills an idle shell).
    ///
    /// When set, `startupCommand` is ignored. Nil → normal interactive shell.
    public var runExecCommand: String?

    public func resume(
        onCwdChange: @escaping (String?) -> Void,
        onTerminate: @escaping () -> Void,
        onProcessExit: ((Int32?) -> Void)? = nil,
        onFirstOutput: (() -> Void)? = nil
    ) {
        // Externally-hosted sessions have no PTY of ours to start —
        // `selectedSession()` / `wireAndResume` reaching here is a no-op.
        guard !isExternal else { return }
        guard view == nil else { return }
        let v = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        v.autoresizingMask = [.width, .height]
        v.configureAppearance()
        v.lagLabelProvider = { [weak self] in self?.displayTitle ?? "terminal" }
        self.view = v
        isRunning = true

        let applyCwd: (String?) -> Void = { [weak self] newCwd in
            guard let self else { return }
            self.cwd = newCwd
            if let newCwd { self.autoTitle = Self.title(fromPath: newCwd) }
            onCwdChange(newCwd)
        }

        let delegate = SessionProcessDelegate(
            onCwdChange: applyCwd,
            onTerminate: { [weak self] exitCode in
                self?.isRunning = false
                onTerminate()
                onProcessExit?(exitCode)
            }
        )
        self.processDelegate = delegate
        v.processDelegate = delegate
        v.cwdHandler = { path in applyCwd(path) }
        if !isClaudeTerminal {
            v.foregroundJobHandler = { [weak self] busy in
                guard let self, self.hasForegroundJob != busy else { return }
                self.hasForegroundJob = busy
            }
        }
        // Compose two responsibilities into the one-shot first-output hook:
        // 1) If a `startupCommand` is set, send it now — the first output
        //    burst is the shell's prompt, meaning `.zshrc` / `.bashrc` /
        //    nvm / direnv have finished loading and PATH is fully set.
        // 2) Then call any caller-supplied handler (RunSession uses this
        //    to flip status `.starting → .running`).
        // Ordering matters: send the command before the caller is notified
        // so subscribers that act on `.running` see the command already in
        // flight. The fixed 200ms delay we used previously raced slow
        // shell-init scripts; this is the correct prompt-ready signal.
        //
        // `runExecCommand` takes priority: when set, the command is launched
        // as the shell's `-c` argument (see the `startProcess` call below),
        // so there is no command to type into the shell on first output —
        // only the caller's `onFirstOutput` (status `.starting → .running`)
        // still fires.
        let pendingStartupCmd: String? = (runExecCommand == nil) ? startupCommand : nil
        if pendingStartupCmd != nil || onFirstOutput != nil {
            v.firstOutputHandler = { [weak v] in
                if let cmd = pendingStartupCmd, !cmd.isEmpty, let v {
                    v.send(txt: cmd + "\n")
                }
                onFirstOutput?()
            }
        }

        let shellPath = Shell.loginShellPath()
        let startDir = effectiveStartDirectory()
        if isClaudeTerminal {
            ClaudeTerminal.ensureProjectHook(at: startDir)
            // Off main: a project or worktree set up by an older app
            // version gets the default skills this version ships.
            DefaultSkillsSync.syncInBackground(projectRoots: [startDir], onlyInitialized: true)
        }
        // Plumb the spawning session's id through env so a Claude child's MCP
        // server can auto-send a "ready" status to the parent right after it
        // subscribes to its own inbox. Only set for Claude terminals; a plain
        // child shell has no use for it.
        let parentSessionID: UUID? = (isClaudeTerminal ? parent?.id : nil)
        var envBlock = Shell.defaultEnvironment(
            projectSocketPath: projectSocketPath,
            sessionID: id,
            parentSessionID: parentSessionID,
            claudeConfigDir: claudeConfigDir
        )
        if !envSetEnvironment.isEmpty {
            envBlock = Self.applyEnvOverrides(envBlock, overrides: envSetEnvironment)
        }
        if let overrides = environmentOverrides, !overrides.isEmpty {
            envBlock = Self.applyEnvOverrides(envBlock, overrides: overrides)
        }
        // Run-config exec mode: launch the command AS the PTY process via
        // `<shell> -l -c "exec <command>"`. `-l` sources the user's login
        // rc files (PATH / nvm / pyenv) before the `-c` command runs;
        // `exec` then replaces the shell with the command so the PTY's
        // process IS the command — its exit code flows to `onProcessExit`
        // and `terminateProcessGroup()` signals its own group. Without
        // `exec` the shell would linger as the command's parent and the
        // group kill would still work, but `exec` keeps the process tree
        // flat and the exit code unwrapped.
        let processArgs: [String]
        if let runCmd = runExecCommand, !runCmd.isEmpty {
            processArgs = ["-l", "-c", "exec \(runCmd)"]
        } else {
            processArgs = []
        }
        v.startProcess(
            executable: shellPath,
            args: processArgs,
            environment: envBlock,
            execName: Shell.loginArgv0(for: shellPath),
            currentDirectory: startDir
        )

        if isClaudeTerminal {
            switch engine {
            case .claude: scheduleClaudeStartup(view: v, cwd: startDir)
            case .grok: scheduleGrokStartup(view: v, cwd: startDir)
            }
        }
        // Non-Claude `startupCommand` is sent from the firstOutputHandler
        // composed above — see the comment there for why we wait for the
        // prompt instead of using a fixed delay.
    }

    /// Merge `overrides` into a `KEY=value` env block, replacing any
    /// pre-existing entry for an overridden key. Order otherwise preserved.
    /// Static so it stays callable from anywhere without `self` plumbing.
    static func applyEnvOverrides(_ block: [String], overrides: [String: String]) -> [String] {
        var out: [String] = []
        out.reserveCapacity(block.count + overrides.count)
        var consumed = Set<String>()
        for entry in block {
            if let eq = entry.firstIndex(of: "="),
               let value = overrides[String(entry[..<eq])] {
                out.append("\(entry[..<eq])=\(value)")
                consumed.insert(String(entry[..<eq]))
            } else {
                out.append(entry)
            }
        }
        for (k, v) in overrides where !consumed.contains(k) {
            out.append("\(k)=\(v)")
        }
        return out
    }

    /// Marks this session as externally hosted and reachable. Called once
    /// by `TerminalStore.addExternalClaudeChild` at adopt time. `isRunning`
    /// flips true here (there is no `resume()` for external sessions) so
    /// the UI's running dot and `selectedSession()`'s resume-if-paused
    /// check both behave.
    public func adoptExternal(pid: Int32) {
        externalHostPid = pid
        isRunning = true
    }

    /// The adopted host process is gone but the session is worth keeping
    /// (it owns a worktree — reaping the row would orphan the worktree with
    /// no Merge & Cleanup handle). Becomes an ordinary PAUSED in-app Claude
    /// session: persisted from now on, and selecting it resumes the
    /// conversation in an Orchestrator PTY (`claude --resume`).
    public func detachExternalHost() {
        externalHostPid = nil
        isRunning = false
    }

    public func terminate() {
        if let pid = externalHostPid {
            // We don't own the PTY — best-effort SIGTERM to the adopted
            // process (ESRCH if the host tab already closed it). The pid
            // is the claude process itself (exec-chained), so this matches
            // in-app close semantics.
            kill(pid, SIGTERM)
            isRunning = false
            return
        }
        cancelClaudeStartup()
        // Drop every armed expectation before the PTY goes away — a
        // closed-then-reused host view must never fire a stale matcher
        // against a new process's output. (`cancelClaudeStartup` already
        // does this; kept explicit so the cancellation contract is local
        // to `terminate` and survives a refactor of `cancelClaudeStartup`.)
        view?.cancelAllExpect()
        // Kill the entire PTY process group, not just the shell pid — see
        // `TerminalHostView.terminateProcessGroup` for why.
        view?.terminateProcessGroup()
        view = nil
        processDelegate = nil
        isRunning = false
        claudeReadyHandler = nil
    }

    /// Retained for call-site compatibility. The per-terminal `CLAUDE_CONFIG_DIR`
    /// machinery was removed (it hid the user's `~/.claude/` login state from
    /// spawned Claudes); the SessionStart hook now lives in
    /// `<cwd>/.claude/settings.local.json`, which is shared and persistent.
    /// Nothing to clean up per terminal.
    public func cleanupClaudeConfigDir() {}

    private func effectiveStartDirectory() -> String {
        let fm = FileManager.default
        if let cwd {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue {
                return cwd
            }
        }
        return fm.homeDirectoryForCurrentUser.path
    }

    private func scheduleClaudeStartup(view: TerminalHostView, cwd: String) {
        cancelClaudeStartup()
        // Resume case: a fresh shell in a reused host view must not inherit
        // matchers armed for the previous process.
        view.cancelAllExpect()
        let resumeID = ClaudeTerminal.resolveResumeID(
            persistedID: claudeSessionID,
            cwd: cwd,
            configDir: claudeConfigDir
        )
        // A one-shot fork instruction wins over a normal resume: launch
        // `claude --resume <forkFromID> --fork-session …` so Claude Code
        // seeds a fresh session from the source's history. Consumed here so
        // it never affects a later rehydrate spawn.
        let forkFromID = forkFromClaudeSessionID
        forkFromClaudeSessionID = nil
        // An Orchestrator crash leaves an agent its daemon took over (e.g.
        // `/background`) alive, and `--resume` refuses a live bg session:
        // attach to it instead, so the terminal shows the agent again.
        let bgJobID = forkFromID == nil
            ? resumeID.flatMap { ClaudeBackgroundSessions.liveJobID(sessionID: $0, configDir: claudeConfigDir) }
            : nil
        if let bgJobID { Log.info("Session.scheduleClaudeStartup: \(resumeID ?? "") is a live background session, attaching to \(bgJobID)") }
        let options = launchOptions.fitted(toModel: model)
        // A local model: the server this terminal uses, started now when
        // the app runs it and it isn't up (`LocalModelServers`).
        let localServer = LocalModelServers.shared.acquire(model: model, effort: effort, session: id)
        let claudeCmd = bgJobID.map { ClaudeTerminal.attachCommand(jobID: $0, configDir: claudeConfigDir) } ?? ClaudeTerminal.launchCommand(
            resumeID: resumeID,
            projectDir: cwd,
            agent: agent,
            model: model,
            effort: effort,
            forkFromID: forkFromID,
            configDir: claudeConfigDir,
            docsFolder: AgentDocsFolders.launchFolder(projectID: projectID, session: id),
            options: options,
            localServer: localServer
        )
        // Optional prefix (e.g. `pnpm install`) is chained with `&&` so
        // Claude only boots if the prefix succeeds. The user sees install
        // output stream in the same terminal; on failure they get a shell
        // prompt and can retry manually.
        // A local server the app started may still be loading its model:
        // the terminal waits for it, like an install prefix.
        let serverWait = bgJobID == nil ? localServer.flatMap { $0.waits ? ClaudeTerminal.localServerWait($0) : nil } : nil
        let cmd: String = {
            var steps: [String] = []
            if let prefix = startupCommandPrefix, !prefix.isEmpty { steps.append(prefix) }
            if let serverWait { steps.append(serverWait) }
            return (steps + [claudeCmd]).joined(separator: " && ")
        }()
        let hasPrefix = (startupCommandPrefix?.isEmpty == false) || serverWait != nil

        // Diagnostic: surface whether the project's prompt-extension was
        // picked up. Shown as a length count rather than the body itself
        // because the extension may contain user-private guidance.
        let extLen = ClaudeTerminal.readPromptExtension(at: cwd)?.count ?? 0
        Log.info("Session.scheduleClaudeStartup: cwd=\(cwd) promptExtension=\(extLen)chars hasPrefix=\(hasPrefix) cmdLen=\(cmd.count) options=\(options.summary)")

        // 200 ms after shell spawn: feed the `claude …` command + newline so
        // Claude boots autonomously. The small delay lets the shell finish
        // initializing before it sees input.
        let runClaude = DispatchWorkItem { [weak view] in
            guard let view else { return }
            view.send(txt: cmd + "\n")
        }
        claudeStartupWorkItems.append(runClaude)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: runClaude)

        // Reactive hybrid startup chain (replaces the old blind +3s `\r`).
        //
        // With an install prefix (`pnpm install && claude …`), `claude`
        // doesn't boot until install finishes — which can take minutes — so
        // the 15s fallback would fire mid-install; it is skipped. The
        // matchers themselves are still armed: they are fresh-only substring
        // matches on needles no package manager prints, so install output
        // cannot trip them, and they wait as long as install takes. Not
        // arming them here left every Node-project worktree agent stuck on
        // the dev-channels dialog until the operator pressed Enter
        // (2026-09-15).
        // An attach re-joins a running agent: no dialogs, whatever it was
        // launched with.
        wireClaudeStartupMatchers(view: view, fallbackAfterSeconds: hasPrefix ? nil : 15,
                                  options: bgJobID == nil ? options : .standard)
    }

    /// Arm the trust → dev-channels → TUI-ready matcher chain plus, when
    /// `fallbackAfterSeconds` is set, the global fallback. Split out of
    /// `scheduleClaudeStartup` only for readability; called exactly once
    /// per spawn.
    private func wireClaudeStartupMatchers(view: TerminalHostView, fallbackAfterSeconds: Int?, options: ClaudeLaunchOptions) {
        // Global fallback. Tracked in `claudeStartupWorkItems` so
        // `cancelClaudeStartup()` (terminate / resume) tears it down. Fires
        // the ready handler if the TUI-ready needle never matches —
        // degrading a Claude-rewording break to a noticeable pause rather
        // than a silent hang. Cancelled by the TUI-ready handler on success.
        let fallback = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Log.info("tui-ready needle did not match within \(fallbackAfterSeconds ?? Self.readyFallbackAfterDialogSeconds)s\(fallbackAfterSeconds == nil ? " of the dev-channels dialog" : ""); firing ready handler anyway")
            if let handler = self.claudeReadyHandler {
                self.claudeReadyHandler = nil
                handler()
            }
        }
        if let seconds = fallbackAfterSeconds {
            claudeStartupWorkItems.append(fallback)
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: fallback)
        }

        // 1. Trust dialog — armed flat. First spawn per cwd only; allowed
        //    to never fire (a resumed/already-trusted spawn skips it).
        //    Disarmed once Claude is past it (dev-channels or ready).
        //    Then Code Mode's one-time confirmation (first Code Mode launch per
        // Claude config dir): "Yes, turn on Code Mode", chosen by its `❯`
        // like the trust dialog ("No, start without it" is highlighted
        // first). Claude Code then restarts itself and shows the rest of
        // the chain (dev-channels dialog, TUI) as usual.
        claudeStartupDialogs = [ClaudeChoiceDialog(.trust, view: view)]
            + (options.codeMode ? [ClaudeChoiceDialog(.codeMode, view: view)] : [])
        for dialog in claudeStartupDialogs { dialog.arm() }

        // 3. TUI-ready matcher: the permission mode's footer.
        let readyNeedle = options.permissionMode.footerNeedle
        let armReady: (TerminalHostView?) -> Void = { [weak self] view in
            view?.expect(text: readyNeedle) { [weak self] in
                guard let self else { return .done }
                fallback.cancel()
                for dialog in self.claudeStartupDialogs { dialog.disarm() }
                if let handler = self.claudeReadyHandler {
                    self.claudeReadyHandler = nil
                    handler()
                }
                return .done
            }
        }

        // Without channels there is no dev-channels dialog: TUI-ready is
        // armed flat. A prefixed spawn still has no fallback, as before.
        guard options.channels else {
            armReady(view)
            return
        }

        // 2. Dev-channels matcher — armed flat. Its handler dismisses the
        //    dialog, THEN arms the TUI-ready matcher. Arming TUI-ready only
        //    here (not up front) is load-bearing: Claude paints the
        //    input-line footer under the dev-channels dialog before
        //    dismissal, so a flat TUI-ready matcher could fire while the
        //    dialog still captured keystrokes and eat the dispatcher's
        //    slash command.
        view.expect(text: ClaudeTerminal.devChannelsDialogNeedle) { [weak self, weak view] in
            for dialog in self?.claudeStartupDialogs ?? [] { dialog.disarm() }
            view?.send(txt: "\r")
            // Claude is up (any install prefix is done), so the ready
            // handler never waits past this. Without it a spawn with a
            // prefix (no global fallback) hung forever when the TUI-ready
            // needle stopped matching (Claude Code 2.1.308, 2026-10-22: PR
            // reviewers never got their brief).
            if fallbackAfterSeconds == nil, let self {
                self.claudeStartupWorkItems.append(fallback)
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(Self.readyFallbackAfterDialogSeconds), execute: fallback)
            }
            // Armed from inside this handler against the post-dismissal
            // repaint.
            armReady(view)
            return .done
        }
    }

    /// After the dev-channels dialog, how long a prefixed spawn waits for
    /// the TUI-ready needle before typing its first prompt anyway.
    static let readyFallbackAfterDialogSeconds = 15

    func cancelClaudeStartup() {
        for item in claudeStartupWorkItems { item.cancel() }
        claudeStartupWorkItems.removeAll()
        for dialog in claudeStartupDialogs { dialog.disarm() }
        claudeStartupDialogs = []
        view?.cancelAllExpect()
    }

    public static func title(fromPath path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let last = (trimmed as NSString).lastPathComponent
        return last.isEmpty ? "/" : last
    }
}

public final class SessionProcessDelegate: LocalProcessTerminalViewDelegate {
    private let onCwdChange: (String?) -> Void
    private let onTerminate: (Int32?) -> Void

    public init(onCwdChange: @escaping (String?) -> Void, onTerminate: @escaping (Int32?) -> Void) {
        self.onCwdChange = onCwdChange
        self.onTerminate = onTerminate
    }

    public func processTerminated(source: TerminalView, exitCode: Int32?) {
        Log.info("processTerminated exitCode=\(String(describing: exitCode))")
        onTerminate(exitCode)
    }

    public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory else {
            onCwdChange(nil)
            return
        }
        if let url = URL(string: directory), url.isFileURL {
            onCwdChange(url.path)
        } else {
            onCwdChange(directory)
        }
    }
}

/// Helpers for Claude-terminals. Owns the project-local SessionStart-hook
/// layout and the rules around `claude --resume <id>` validation.
public enum ClaudeTerminal {
    /// The flags of a launch with the standard options (channels,
    /// `--dangerously-skip-permissions`, `--chrome`); a terminal's own
    /// options (`ClaudeLaunchOptions.flags`) are what `launchCommand` uses.
    public static var baseFlags: [String] { ClaudeLaunchOptions.standard.flags }

    /// The Down arrow key, as a terminal sends it.
    static let arrowDown = "\u{1b}[B"

    // MARK: Startup-chain needle constants
    //
    // These three substrings drive `Session.scheduleClaudeStartup`'s
    // reactive matcher chain — each is matched against the *ANSI-stripped*
    // PTY output by `ExpectationRegistry`.
    //
    // IMPORTANT — the strings are intentionally SPACE-FREE. Claude Code
    // paints inter-word spacing in its dialogs with CSI cursor-move escape
    // sequences, not literal space bytes. The ANSI strip machine removes
    // those escapes, so the stripped dialog text is contiguous
    // ("WARNING:Loading…", not "WARNING: Loading…"). A needle with spaces
    // would never match. Do NOT "fix" these by re-adding spaces — verified
    // against the PRD_17 byte-capture spike.

    // Trust-folder prompt ("Quick safety check", first spawn in a cwd
    // Claude hasn't trusted): its needles live in `ClaudeChoiceDialog.trust`, which
    // reads the highlighted option (`❯No,exit` first since at least
    // 2.1.325) and presses Down until `❯Yes,Itrustthisfolder`, then Enter.
    // Symptom on break: the agent sits on the dialog (or quits, if Enter
    // lands on "No, exit"); the 15s fallback then types into the dialog.


    /// Dev-channels warning prompt — shown because we spawn with
    /// `--dangerously-load-development-channels`.
    ///
    /// - Matches today: the start of the warning headline ("WARNING: Loading
    ///   development channels"), stripped form. Without "channels": a
    ///   terminal under about 40 columns wraps the headline there, and the
    ///   matcher drops spaces, not line breaks (the Video tab's agent in a
    ///   900pt window sat on the dialog, 2026-12-17).
    /// - When it appears: every spawn (fresh or resumed) with channels on
    ///   (`ClaudeLaunchOptions.channels`, the default). With channels off
    ///   the flag isn't passed, there is no dialog, and the TUI-ready
    ///   matcher is armed flat.
    /// - Symptom on break: the dev-channels dialog is left blocking; Claude
    ///   never reaches its TUI. The TUI-ready matcher (armed only inside
    ///   this dialog's handler) never arms, so the 15s fallback fires and
    ///   the user sees a stuck warning prompt plus a 15s pause.
    ///   Since 2026-12-18 the matcher drops line breaks as well, so a wrap
    ///   anywhere in the needle no longer hides it.
    public static let devChannelsDialogNeedle: String = "WARNING:Loadingdevelopment"

    /// TUI-ready signal — Claude's prompt is painted and accepting input.
    ///
    /// - Matches today: the input-line footer mode indicator, stripped form
    ///   `bypasspermissionson` (a fragment of "bypass permissions on
    ///   (shift+tab to cycle)" — the fragment alone is used because the
    ///   parenthetical cycling text is more likely to change).
    /// - When it appears: every spawn, but Claude paints this footer
    ///   *under* the dev-channels dialog before that dialog is dismissed —
    ///   so the TUI-ready matcher must be armed only AFTER the dev-channels
    ///   `\r`, never up front (see `scheduleClaudeStartup`).
    /// - Symptom on break: the kanban dispatcher's `/orc-pm implement …`
    ///   slash command is not auto-typed when the prompt renders; the 15s
    ///   fallback fires it instead, so the user sees a 15-second pause
    ///   between clicking the kanban play button and the command appearing.
    /// The bypass mode's footer; a terminal launched in another permission
    /// mode waits for that mode's (`ClaudePermissionMode.footerNeedle`).
    public static let tuiReadyNeedle: String = ClaudePermissionMode.bypassPermissions.footerNeedle

    /// Idempotently installs `SessionStart` and `Stop` hooks into
    /// `<projectDir>/.claude/settings.local.json`. The hook commands are
    /// `<orc> session "$ORCHESTRATOR_SESSION_ID"` and
    /// `<orc> agent-stop "$ORCHESTRATOR_SESSION_ID"` — the shell expands the
    /// env var at hook-fire time, so a single pair of entries serves every
    /// Orchestrator-spawned Claude in this project. For non-Orchestrator
    /// Claudes (no `ORCHESTRATOR_SESSION_ID` in env), both subcommands exit 0
    /// silently.
    ///
    /// Best-effort: any file/dir write failure is logged and ignored — the
    /// Claude terminal still starts; only session-id capture / narration for
    /// that spawn is lost.
    public static func ensureProjectHook(at projectDir: String) {
        let fm = FileManager.default
        let claudeDir = (projectDir as NSString).appendingPathComponent(".claude")
        do {
            try fm.createDirectory(atPath: claudeDir, withIntermediateDirectories: true)
        } catch {
            Log.info("ClaudeTerminal.ensureProjectHook: cannot create \(claudeDir): \(error)")
            return
        }

        let settingsURL = URL(fileURLWithPath: claudeDir).appendingPathComponent("settings.local.json")
        let orcPath = orcBinaryPath() ?? "orc"
        let quotedOrc = shellQuote(orcPath)
        let sessionStartCommand = "\(quotedOrc) session \"$ORCHESTRATOR_SESSION_ID\""
        let stopCommand = "\(quotedOrc) agent-stop \"$ORCHESTRATOR_SESSION_ID\""
        let stateCommand = "\(quotedOrc) agent-state \"$ORCHESTRATOR_SESSION_ID\""

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = obj
        }

        var hooks = root["hooks"] as? [String: Any] ?? [:]
        let homeworkCommand = "\(quotedOrc) homework \"$ORCHESTRATOR_SESSION_ID\""
        // Hooks an older app wrote with a subcommand today's `orc` no longer has
        // (`claude-session`): they fail on every start. Gone first, so the Lab
        // doesn't take a file holding only those for one already set up.
        var changed = pruneStaleOrcHooks(&hooks)
        // The checker script is the app's own (`<AppName>/hooks`, never the
        // other app's): refreshed on every launch, the Lab's too. Until
        // 2026-12-18 the Lab's return below skipped it, so a project the Lab
        // had set up kept running the script of the Lab's first launch.
        let denylistScript = BashDenylistHook.installShared()
        // The hooks file is shared with the daily driver. The Lab leaves one
        // it already set up alone: its agents still reach the Lab, because
        // `orc` routes by `$ORCHESTRATOR_SOCKET`, not by which bundle it is.
        // It only adds the homework hook a daily driver without it never wrote.
        if AppFlavor.isLab,
           let blocks = hooks["SessionStart"] as? [[String: Any]],
           blocks.contains(where: isOrchestratorHookBlock) {
            let missing = homeworkEvents.filter { !((hooks[$0] as? [[String: Any]]) ?? []).contains(where: isHomeworkHookBlock) }
            guard changed || !missing.isEmpty else { return }
            for event in missing { _ = mergeHomeworkHook(&hooks, eventKey: event, command: homeworkCommand) }
            root["hooks"] = hooks
            writeSettings(root, to: settingsURL)
            return
        }
        // The homework check (feature `homework-check`): its own hook, the only one that prints.
        for event in homeworkEvents where mergeHomeworkHook(&hooks, eventKey: event, command: homeworkCommand) {
            changed = true
        }

        if mergeOrchestratorHook(&hooks, eventKey: "SessionStart", command: sessionStartCommand) {
            changed = true
        }
        if mergeOrchestratorHook(&hooks, eventKey: "Stop", command: stopCommand) {
            changed = true
        }
        // Agent activity (Team-row "needs you" / "finished" badges).
        for sub in AgentActivity.hookSubscriptions {
            if mergeStateHook(&hooks, eventKey: sub.event, matcher: sub.matcher, command: stateCommand) {
                changed = true
            }
        }
        // Bash denylist: point a PreToolUse (matcher: Bash) hook at the
        // checker script installed above, so dangerous commands are denied
        // before they run.
        if mergeDenylistHook(&hooks, scriptPath: denylistScript) {
            changed = true
        }
        if !changed { return }
        root["hooks"] = hooks
        writeSettings(root, to: settingsURL)
    }

    private static func writeSettings(_ root: [String: Any], to settingsURL: URL) {
        do {
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            Log.info("ClaudeTerminal.ensureProjectHook: write \(settingsURL.path) failed: \(error)")
        }
    }

    /// The events `orc homework` runs on: an agent's finished turn and a prompt reaching it.
    static let homeworkEvents = ["Stop", "UserPromptSubmit"]

    /// Identity-keyed merge of one `orc homework` block under `hooks[eventKey]`, same contract
    /// as `mergeOrchestratorHook`. Its `timeout` is a little above the hook's own 3 s wait.
    static func mergeHomeworkHook(_ hooks: inout [String: Any], eventKey: String, command: String) -> Bool {
        let fresh: [String: Any] = [
            "hooks": [
                ["type": "command", "command": command, "timeout": HomeworkHook.hookTimeout],
            ],
        ]
        return mergeOwnedBlock(&hooks, eventKey: eventKey, isOwned: isHomeworkHookBlock, fresh: fresh)
    }

    /// True iff `block` runs `<…/orc> homework …` (signature only, like `isStateHookBlock`).
    static func isHomeworkHookBlock(_ block: [String: Any]) -> Bool {
        guard let inner = block["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { entry in
            guard (entry["type"] as? String) == "command",
                  let command = entry["command"] as? String else { return false }
            let tokens = tokenizeShellCommand(command)
            return tokens.count >= 2 && (tokens[0] as NSString).lastPathComponent == "orc" && tokens[1] == "homework"
        }
    }

    /// Identity-keyed merge of one Orchestrator hook block under
    /// `hooks[eventKey]`. Drops every existing Orchestrator-owned block,
    /// appends exactly one fresh block carrying `command`, and leaves all
    /// user-authored blocks intact in their original order. Returns true
    /// only when the resulting `hooks[eventKey]` array differs from the
    /// input — so a file already holding exactly the desired block yields
    /// no write. Pure: no file I/O, unit-testable.
    static func mergeOrchestratorHook(
        _ hooks: inout [String: Any],
        eventKey: String,
        command: String
    ) -> Bool {
        let freshBlock: [String: Any] = [
            "hooks": [
                ["type": "command", "command": command],
            ],
        ]
        return mergeOwnedBlock(&hooks, eventKey: eventKey, isOwned: isOrchestratorHookBlock, fresh: freshBlock)
    }

    /// Shared body of the hook merges: drop every block `isOwned` claims and
    /// append `fresh`, leaving other blocks in order. A single owned block
    /// already equal to `fresh` is a no-op wherever it sits — several merges
    /// share one event array (Stop: narration + activity; PreToolUse:
    /// denylist + activity), and position-sensitive equality would make
    /// each one reshuffle the others and rewrite the file on every spawn.
    static func mergeOwnedBlock(
        _ hooks: inout [String: Any],
        eventKey: String,
        isOwned: ([String: Any]) -> Bool,
        fresh: [String: Any]
    ) -> Bool {
        let entries = hooks[eventKey] as? [[String: Any]] ?? []
        let owned = entries.filter(isOwned)
        if owned.count == 1, hookBlocksEqual(owned[0], fresh) { return false }
        hooks[eventKey] = entries.filter { !isOwned($0) } + [fresh]
        return true
    }

    /// Identity-keyed merge of one `orc agent-state` block under
    /// `hooks[eventKey]`, same contract as `mergeOrchestratorHook`.
    static func mergeStateHook(
        _ hooks: inout [String: Any],
        eventKey: String,
        matcher: String?,
        command: String
    ) -> Bool {
        var fresh: [String: Any] = [
            "hooks": [
                ["type": "command", "command": command, "timeout": 5],
            ],
        ]
        if let matcher { fresh["matcher"] = matcher }
        return mergeOwnedBlock(&hooks, eventKey: eventKey, isOwned: isStateHookBlock, fresh: fresh)
    }

    /// True iff `block` runs `<…/orc> agent-state …` (signature only, like
    /// `isOrchestratorHookBlock`). The pre-rename `claude-state` spelling is
    /// still recognized so stale blocks in a project's settings get pruned.
    static func isStateHookBlock(_ block: [String: Any]) -> Bool {
        guard let inner = block["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { entry in
            guard (entry["type"] as? String) == "command",
                  let command = entry["command"] as? String else { return false }
            let tokens = tokenizeShellCommand(command)
            return tokens.count >= 2
                && (tokens[0] as NSString).lastPathComponent == "orc"
                && (tokens[1] == "agent-state" || tokens[1] == "claude-state")
        }
    }

    /// Identity-keyed merge of the Bash-denylist PreToolUse block. Same
    /// contract as `mergeOrchestratorHook`: drops every existing
    /// denylist-owned block (any install path — recognition is by the
    /// script's basename, so a stale Application Support path from an
    /// old namespace is pruned), appends exactly one fresh block, and
    /// leaves user-authored PreToolUse blocks intact in their original
    /// order. Returns true only when `hooks["PreToolUse"]` changed.
    static func mergeDenylistHook(
        _ hooks: inout [String: Any],
        scriptPath: String
    ) -> Bool {
        let freshBlock: [String: Any] = [
            "matcher": "Bash",
            "hooks": [
                [
                    "type": "command",
                    "command": shellQuote(scriptPath),
                    "timeout": 10,
                    "statusMessage": "Checking command against denylist",
                ],
            ],
        ]
        return mergeOwnedBlock(&hooks, eventKey: "PreToolUse", isOwned: isDenylistHookBlock, fresh: freshBlock)
    }

    /// True iff `block` carries a command whose first token's basename
    /// is the denylist checker script. Signature-only recognition, same
    /// rule as `isOrchestratorHookBlock` — never consults the filesystem.
    static func isDenylistHookBlock(_ block: [String: Any]) -> Bool {
        guard let inner = block["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { entry in
            guard (entry["type"] as? String) == "command",
                  let command = entry["command"] as? String,
                  let first = tokenizeShellCommand(command).first else { return false }
            return (first as NSString).lastPathComponent == BashDenylistHook.scriptName
        }
    }

    /// True iff `block` is a `{hooks: [{type:"command", command:…}]}` matcher
    /// whose command is an Orchestrator `orc session`/`orc agent-stop`
    /// invocation. Recognition is by command SIGNATURE only — it never
    /// consults the filesystem, so a stale bundle path (`OrchestratorV2.app`)
    /// is still recognized and pruned.
    static func isOrchestratorHookBlock(_ block: [String: Any]) -> Bool {
        guard let inner = block["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { entry in
            (entry["type"] as? String) == "command"
                && isOrchestratorHookCommand(entry["command"] as? String)
        }
    }

    /// True iff `command` is an Orchestrator hook invocation: its first
    /// token (after stripping shell quotes) has basename `orc`, and its
    /// second token is `session` or `agent-stop` (or their pre-rename
    /// `claude-session` / `claude-stop`, so stale blocks get pruned). The
    /// bundle path preceding `orc` is irrelevant — any path, resolving or
    /// not, matches.
    static func isOrchestratorHookCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        let tokens = tokenizeShellCommand(command)
        guard tokens.count >= 2 else { return false }
        let orcPath = tokens[0]
        let basename = (orcPath as NSString).lastPathComponent
        guard basename == "orc" else { return false }
        return ["session", "agent-stop", "claude-session", "claude-stop"].contains(tokens[1])
    }

    /// Every subcommand today's `orc` answers (`Sources/orc/main.swift`; keep in step).
    static let orcSubcommands: Set<String> = [
        "mcp", "session", "agent-stop", "agent-state", "homework", "adopt", "worktree",
        "list", "new", "close", "rename", "queue", "select", "whoami",
        "agents", "send", "recv", "messages", "help", "-h", "--help",
    ]

    /// True iff `command` runs an app bundle's `orc` (`….app/Contents/MacOS/orc`) with a
    /// subcommand it no longer has: `orc` answers "unknown command" and Claude Code shows
    /// "SessionStart:startup hook failed" (run-is-fun's June `claude-session`, 2026-11-18).
    static func isStaleOrcCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        let tokens = tokenizeShellCommand(command)
        guard tokens.count >= 2, tokens[0].hasSuffix(".app/Contents/MacOS/orc") else { return false }
        return !orcSubcommands.contains(tokens[1])
    }

    /// Removes every stale `orc` entry (`isStaleOrcCommand`) under every event, and a block
    /// it leaves empty. Every other entry and block stays as it was. True when anything went.
    static func pruneStaleOrcHooks(_ hooks: inout [String: Any]) -> Bool {
        var changed = false
        for (event, value) in hooks {
            guard let blocks = value as? [[String: Any]] else { continue }
            var kept: [[String: Any]] = []
            for var block in blocks {
                guard let inner = block["hooks"] as? [[String: Any]] else { kept.append(block); continue }
                let live = inner.filter { !(($0["type"] as? String) == "command" && isStaleOrcCommand($0["command"] as? String)) }
                if live.count == inner.count { kept.append(block); continue }
                changed = true
                if live.isEmpty { continue }
                block["hooks"] = live
                kept.append(block)
            }
            if kept.count != blocks.count || changed { hooks[event] = kept }
        }
        return changed
    }

    /// Splits a command string on unquoted whitespace and strips surrounding
    /// single/double quotes from each token (collapsing the `'\''`
    /// single-quote-escape `shellQuote` emits). Good enough for the simple
    /// hook commands we recognize — not a full POSIX parser.
    static func tokenizeShellCommand(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character? = nil
        var i = command.startIndex
        while i < command.endIndex {
            let ch = command[i]
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "'" || ch == "\"" {
                quote = ch
                inToken = true
            } else if ch == " " || ch == "\t" || ch == "\n" {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
            i = command.index(after: i)
        }
        if inToken { tokens.append(current) }
        return tokens
    }

    /// Structural equality of two hook blocks via their JSON serialization
    /// (sorted keys). Used to decide whether the merge actually changed the
    /// array — `[String: Any]` isn't `Equatable`.
    private static func hookBlocksEqual(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        guard let da = try? JSONSerialization.data(withJSONObject: a, options: [.sortedKeys]),
              let db = try? JSONSerialization.data(withJSONObject: b, options: [.sortedKeys]) else {
            return false
        }
        return da == db
    }

    /// Decides whether a persisted `claudeSessionID` is still resumable. If the
    /// corresponding transcript file under `<config dir>/projects/<encoded-cwd>/`
    /// is missing, returns nil so the caller launches a fresh Claude.
    /// `configDir` is the Claude profile the launch will use (nil = master
    /// `~/.claude`): a project moved to another profile starts fresh
    /// conversations, since that account has no transcripts of its own.
    public static func resolveResumeID(persistedID: String?, cwd: String, configDir: String? = nil) -> String? {
        guard let id = persistedID, !id.isEmpty else { return nil }
        let path = ClaudeHome.transcriptPath(configDir: configDir, cwd: cwd, sessionID: id)
        return FileManager.default.fileExists(atPath: path) ? id : nil
    }

    /// Claude Code's encoding for `~/.claude/projects/<dir>/`: every
    /// character but an ASCII letter or digit becomes `-`. Empirically
    /// matches a live `~/.claude/projects` listing on macOS.
    public static func encodeProjectPath(_ path: String) -> String {
        let stripped = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        var out = ""
        for ch in stripped {
            // Claude Code keeps ASCII letters and digits and turns every
            // other character into `-` (all 234 folders of this Mac's
            // `projects/` hold only those, 2026-12-18). Folding only `/`,
            // `.` and `_` missed the space of "Application Support": the
            // Assistant's and the Video tab's agents, homed there, never
            // found their transcript, so every app launch started them on a
            // new conversation. Underscores had done the same before.
            if ch.isASCII, ch.isLetter || ch.isNumber { out.append(ch) }
            else { out.append("-") }
        }
        return out
    }

    /// Builds the exact command we feed into the PTY to start Claude. If
    /// `resumeID` is non-nil, `--resume <id>` is inserted first; otherwise a
    /// fresh Claude is launched with the base flags.
    ///
    /// `projectDir` is consulted for `<projectDir>/.claude/prompt-extension.md`
    /// — when present and non-empty, its contents are appended via
    /// `--append-system-prompt <body>` so the project's system-prompt extension
    /// reaches the model. Single-quote-escaped like every other arg, so even
    /// multi-line markdown survives the shell intact.
    ///
    /// `forkFromID`, when non-nil, takes precedence over `resumeID`: it emits
    /// `claude --resume <forkFromID> --fork-session …`, which makes Claude Code
    /// start a NEW session seeded with that session's full history (the source
    /// session is left untouched). Used by the Team "Fork" action.
    ///
    /// Always spelled `env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 … claude …`
    /// (`noExitHandoff`). `configDir`, when non-nil, is the project's Claude
    /// profile: `CLAUDE_CONFIG_DIR='<dir>'` joins the assignments. An inline
    /// assignment (not just the PTY env) because this string is also what
    /// `orc adopt` execs inside an IDE terminal whose env we don't own, and
    /// because a login shell's rc files can't override it. Spelled through
    /// `env` because `orc adopt` runs `exec <command>`, and a bare
    /// `VAR=x` word after `exec` is taken as the program name ("no such
    /// file or directory: CLAUDE_CONFIG_DIR=…").
    public static func launchCommand(resumeID: String?, projectDir: String? = nil, agent: String? = nil, model: String? = nil, effort: String? = nil, forkFromID: String? = nil, configDir: String? = nil, docsFolder: String? = nil, options: ClaudeLaunchOptions = .standard, localServer: LocalModelEndpoint? = nil) -> String {
        // A local model (`LocalModels`): the options it can run with, and
        // the server's address among the `env` assignments.
        let local = LocalModels.named(model)
        let options = options.fitted(toModel: model)
        var parts = ["claude"]
        if let forkFromID {
            parts.append(contentsOf: ["--resume", forkFromID, "--fork-session"])
        } else if let resumeID {
            parts.append(contentsOf: ["--resume", resumeID])
        }
        parts.append(contentsOf: options.flags)
        // The project's one docs folder (`AgentDocsFolders`), set only when
        // its docs are ready: an agent in a worktree edits the docs there,
        // outside its cwd. `--add-dir` is variadic like `--mcp-config`, so a
        // flag must follow it — `--mcp-config` does.
        if let docsFolder, !docsFolder.isEmpty {
            parts.append(contentsOf: ["--add-dir", docsFolder])
        }
        // The `orchestrator` MCP server rides on the command line instead of
        // a `.mcp.json` in the working tree, so worktrees (and the user's
        // repo) never carry an Orchestrator-only config diff. No `env`
        // block: `orc mcp` inherits `ORCHESTRATOR_SOCKET` from the shell
        // (`Shell.defaultEnvironment`, or `orc adopt`'s setenv). Outranks a
        // stale `orchestrator` entry left in a project's `.mcp.json`.
        // `--mcp-config` is variadic, so it must be followed by a flag or
        // the end of the line — every later token here is a flag.
        parts.append(contentsOf: ["--mcp-config", mcpConfigJSON()])
        // `--agent` makes claude boot AS the named subagent: it reads
        // `<projectDir>/.claude/agents/<name>.md` and applies the full
        // frontmatter contract (tools whitelist, model, mcpServers, etc.).
        // Without this flag the spawn is a default-identity Claude that
        // happens to receive a task-shaped channel message — none of the
        // frontmatter knobs (especially the MCP-excluding `tools:`
        // whitelist) take effect. We do NOT verify the agent file exists
        // here — the caller (ControlServer.new_agent_terminal) validates
        // upfront so we can surface a clean error before spawning.
        if let agent, !agent.isEmpty {
            parts.append(contentsOf: ["--agent", agent])
        }
        // Per-terminal model override. A CLI `--model` flag outranks an agent
        // file's `model:` frontmatter, so this wins when both are present —
        // which is the point: the spawner chooses
        // the model for a worker regardless of the agent default.
        if let model, !model.isEmpty {
            parts.append(contentsOf: ["--model", model])
        }
        // Same precedence for effort: the CLI flag outranks the agent file's
        // `effort:` frontmatter.
        // A local model's thinking is set on its server, not per request.
        if let effort, !effort.isEmpty, local == nil {
            parts.append(contentsOf: ["--effort", effort])
        }
        // The one place the appended system prompt is assembled: the
        // project's prompt extension, then the docs block when the docs are
        // ready (`AgentDocsPrompt`).
        let docs = docsFolder.flatMap { $0.isEmpty ? nil : $0 }
        // A local agent also learns how to answer the messages typed into
        // its prompt (it has no channel).
        let ownPrompt = [projectDir.flatMap(readPromptExtension(at:)), local == nil ? nil : LocalModels.channelGuidance]
            .compactMap { $0 }.joined(separator: "\n\n")
        if let extensionBody = AgentDocsPrompt.extended(ownPrompt.isEmpty ? nil : ownPrompt, docsFolder: docs) {
            parts.append(contentsOf: ["--append-system-prompt", extensionBody])
        }
        let localEnv = (local.map { $0.environment(localServer ?? $0.ownEndpoint) } ?? []).map { "\($0.name)=\(shellQuote($0.value))" }
        return envPrefixed(parts, configDir: configDir, extraEnv: options.environment + localEnv)
    }

    /// Typed before `claude` for a local server the app started: waits in
    /// the terminal until its `/health` answers 200 (503 while the model
    /// loads).
    static func localServerWait(_ endpoint: LocalModelEndpoint) -> String {
        let health = shellQuote(endpoint.baseURL + "/health")
        return "{ echo 'Waiting for the local model at \(endpoint.baseURL)'; until curl -sf -o /dev/null -m 2 \(health); do sleep 1; done; }"
    }

    /// `claude attach <jobID>` under the same env as `launchCommand`: the
    /// conversation is held by Claude Code's background daemon
    /// (`ClaudeBackgroundSessions`), where `--resume` is refused. The
    /// profile's `CLAUDE_CONFIG_DIR` matters: each config dir has its own
    /// daemon.
    public static func attachCommand(jobID: String, configDir: String? = nil) -> String {
        envPrefixed(["claude", "attach", jobID], configDir: configDir)
    }

    private static func envPrefixed(_ parts: [String], configDir: String?, extraEnv: [String] = []) -> String {
        let command = parts.map(shellQuote).joined(separator: " ")
        var env = [noExitHandoff] + extraEnv
        if let configDir, !configDir.isEmpty {
            env.append("CLAUDE_CONFIG_DIR=\(shellQuote(configDir))")
        }
        return "env \(env.joined(separator: " ")) \(command)"
    }

    /// Claude Code's "exit handoff": a Claude that exits (or loses its
    /// terminal) while background agents or shells run is re-hosted in
    /// Claude Code's daemon so they keep going. The daemon relaunches it
    /// without our flags (no `--dangerously-load-development-channels`,
    /// so channel pushes are dropped) and with this terminal's
    /// `ORCHESTRATOR_SESSION_ID` frozen in its env, so once the terminal
    /// closes, every orc call it makes is refused ("sender not in current
    /// project"). An Orchestrator agent's work belongs to its terminal:
    /// closing the terminal ends it.
    static let noExitHandoff = "CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1"

    /// The inline `--mcp-config` payload: the `orchestrator` stdio server.
    static func mcpConfigJSON() -> String {
        let config = ["mcpServers": ["orchestrator": [
            "command": ProjectInitializer.resolveOrcBinary(),
            "args": ["mcp"],
        ]]]
        let data = (try? JSONSerialization.data(
            withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Read `<projectDir>/.claude/prompt-extension.md`. Returns nil if missing
    /// or unreadable, an empty string body trims to nil so we don't pass an
    /// empty `--append-system-prompt ''` (Claude treats it as a no-op but the
    /// extra arg is just noise in the launched command line).
    public static func readPromptExtension(at projectDir: String) -> String? {
        let path = (projectDir as NSString)
            .appendingPathComponent(".claude/prompt-extension.md")
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func orcBinaryPath() -> String? {
        guard let exec = Bundle.main.executablePath else { return nil }
        let dir = (exec as NSString).deletingLastPathComponent
        let candidate = (dir as NSString).appendingPathComponent("orc")
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }
}
