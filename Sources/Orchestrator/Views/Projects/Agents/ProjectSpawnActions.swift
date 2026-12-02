import AppKit
import OrchestratorCore

/// The project's spawn / fork / close actions, aimed at the picked
/// checkout: the session tabs, the "+" menu and the empty checkout screen.
@MainActor
struct ProjectSpawnActions {
    let root: RootProject
    let store: TerminalStore
    let state: AppState

    /// The picked checkout as it can be shown (a vanished worktree reads as
    /// the main checkout).
    var scope: WorktreeScope {
        WorktreeChoices.resolved(state.worktreeScope, in: WorktreeChoices.choices(for: root))
    }

    func target(available: [AgentAvailability] = [], launch: AgentLaunchConfig? = nil) -> NewAgentTarget {
        var target = TeamSpawner.target(root: root, scope: scope, available: available)
        target.launch = launch
        return target
    }

    /// A new agent with `config` in the picked checkout, selected.
    func spawnAgent(_ config: AgentLaunchConfig) {
        let target = target()
        let session = TeamSpawner.spawn(.init(config, worktreePath: target.worktreePath,
                                              worktreeBranch: target.worktreeBranch),
                                        in: root, store: store)
        state.selectTerminalSession(session.id)
    }

    /// `spawnAgent(_:)` when that engine can start here, else why not.
    func spawnAgentIfAvailable(_ config: AgentLaunchConfig) {
        let availability = AgentAvailability.check(config.engine, for: root)
        guard availability.isAvailable else {
            TeamSpawner.presentUnavailable(availability.reason ?? "\(config.engine.label) is not available.")
            return
        }
        spawnAgent(config)
    }

    /// A one-click start on `engine` (an engine tile): the last plain
    /// configuration used on it, else its defaults. No picker.
    func quickStartAgent(_ engine: AgentEngine) {
        spawnAgentIfAvailable(AgentLaunchRecentsStore.shared.quickStart(engine))
    }

    /// A shell under the project root, in the picked checkout, selected.
    func spawnShell() {
        let session = store.addChild(ofRoot: root, initialCwd: target().worktreePath)
        state.selectTerminalSession(session.id)
    }

    func openNativeTerminal() {
        OpenInEditors.openNativeTerminal(at: target().worktreePath ?? root.cwd)
    }

    /// A child terminal under `parent`, selected. A Claude child is a quick
    /// start: the last plain Claude configuration used, else the defaults.
    func spawnChild(of parent: TerminalSession, claude: Bool) {
        let session: TerminalSession
        if claude {
            let config = AgentLaunchRecentsStore.shared.quickStart(.claude)
            AgentLaunchRecentsStore.shared.record(config)
            session = store.addClaudeChild(of: parent, model: config.model, effort: config.effort,
                                           launchOptions: ClaudeLaunchOptionsStore.shared.options)
        } else {
            session = store.addChild(of: parent)
        }
        state.selectTerminalSession(session.id)
    }

    /// Branch a Claude conversation into a new Team member
    /// (`claude --resume <id> --fork-session`), selected.
    func fork(_ source: TerminalSession) {
        guard let session = store.forkClaudeTeamMember(from: source) else { return }
        state.selectTerminalSession(session.id)
    }

    /// Clears the selection BEFORE `store.remove`, so `TerminalDetail`
    /// doesn't render once more with a session that left the tree.
    func close(_ session: TerminalSession) {
        if state.selectedSessionID == session.id {
            state.selectTerminalSession(nil)
        }
        store.remove(session)
    }

    func cleanupWorktree(of session: TerminalSession, worktreeKey: String?) {
        state.worktreeCleanupTarget = WorktreeCleanupTarget(
            worktreePath: worktreeKey ?? session.worktreePath ?? "",
            branch: session.worktreeBranch,
            rootPath: root.cwd
        )
    }

    func setWorktreeColor(_ color: WorktreeColor, worktreeKey: String?) {
        guard let worktreeKey else { return }
        root.setWorktreeColor(color, forPath: worktreeKey)
        store.scheduleSave()
    }
}
