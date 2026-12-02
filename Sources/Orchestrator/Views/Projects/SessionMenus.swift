import AppKit
import SwiftUI
import OrchestratorCore

/// Inline-rename trigger. A context-menu item posts a NotificationCenter
/// event keyed by the session UUID; each tab subscribes via `onReceive`
/// and flips itself into rename mode only if the UUID matches its own.
enum SessionRename {
    static let begin = Notification.Name("orchestrator.beginSessionRename")

    @MainActor
    static func beginRename(_ session: TerminalSession) {
        NotificationCenter.default.post(name: begin, object: session.id)
    }

    /// Applies an inline rename: an empty draft resets to the auto title,
    /// and a name taken in the project gets a unique suffix.
    @MainActor
    static func commit(_ draft: String, to session: TerminalSession, store: TerminalStore) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let deduped = store.uniqueDisplayTitle(
            proposed: trimmed.isEmpty ? nil : trimmed,
            inProjectID: session.projectID,
            excludingSessionID: session.id
        )
        session.setCustomTitle(deduped ?? "")
        store.scheduleSave()
    }
}

/// Right-click items of an agent's tab.
struct AgentSessionMenuItems: View {
    @ObservedObject var session: TerminalSession
    var currentColor: WorktreeColor? = nil
    let onFork: () -> Void
    let onCleanupWorktree: () -> Void
    var onSetWorktreeColor: (WorktreeColor) -> Void = { _ in }
    let onClose: () -> Void
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        Button("Rename\u{2026}") { SessionRename.beginRename(session) }
        // Branch the conversation into a new Team member via
        // `claude --resume <id> --fork-session`. Only possible once the
        // source's Claude has booted far enough to capture a session id.
        Button("Branch") { onFork() }
            .disabled(session.claudeSessionID == nil)
            .help(session.claudeSessionID == nil
                  ? "Branch available once this agent's Claude session has started"
                  : "Start a new Team member from a copy of this conversation")
        if session.customTitle != nil {
            Button("Reset Name") {
                session.customTitle = nil
                store.scheduleSave()
            }
        }
        if !session.isExternal {
            let other: AgentEngine = session.engine == .claude ? .grok : .claude
            Button("Relaunch on \(other.shortLabel)") { relaunch(on: other) }
                .help("Restart this agent on \(other.label): a fresh conversation in the same place and name")
        }
        SessionEnvSetMenu(session: session)
        HomeworkCheckMenu(session: session)
        if session.worktreePath != nil {
            Divider()
            Menu("Worktree Color") {
                ForEach(WorktreeColor.allCases, id: \.self) { color in
                    Button {
                        onSetWorktreeColor(color)
                    } label: {
                        if color == currentColor {
                            Label(color.displayName, systemImage: "checkmark")
                        } else {
                            Text(color.displayName)
                        }
                    }
                }
            }
            Button("Merge & Cleanup Worktree\u{2026}") { onCleanupWorktree() }
        }
        Divider()
        Button("Close", role: .destructive) { onClose() }
    }

    /// Only when that engine can start in this project; otherwise explain.
    private func relaunch(on engine: AgentEngine) {
        guard let root = store.findRoot(session.projectID) else { return }
        let availability = AgentAvailability.check(engine, for: root)
        guard availability.isAvailable else {
            TeamSpawner.presentUnavailable(availability.reason ?? "\(engine.label) is not available.")
            return
        }
        store.relaunch(session, on: engine)
    }
}

/// Right-click items of a plain shell's tab.
struct ShellSessionMenuItems: View {
    @ObservedObject var session: TerminalSession
    let actions: ProjectSpawnActions
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        Button("Rename\u{2026}") {
            SessionRename.beginRename(session)
        }
        FavoriteTabButton(isFavorite: actions.root.isFavoriteTab(session.id.uuidString)) {
            let id = session.id.uuidString
            actions.root.setFavoriteTab(id, !actions.root.isFavoriteTab(id))
            store.scheduleSave()
        }
        Button("New Child Terminal Here") {
            actions.spawnChild(of: session, claude: false)
        }
        Button("New Claude Code Child Terminal Here") {
            actions.spawnChild(of: session, claude: true)
        }
        if session.customTitle != nil {
            Button("Reset Name") {
                session.customTitle = nil
                store.scheduleSave()
            }
        }
        SessionEnvSetMenu(session: session)
        if session.worktreePath != nil {
            Divider()
            Button("Merge & Cleanup Worktree\u{2026}") {
                actions.state.worktreeCleanupTarget = WorktreeCleanupTarget(
                    session: session,
                    rootPath: actions.root.cwd
                )
            }
        }
        Divider()
        Button("Close", role: .destructive) {
            actions.close(session)
        }
    }
}

/// A run configuration's actions on one checkout: its tab, the "+" menu and
/// the empty checkout screen.
@MainActor
struct RunConfigActions {
    let config: RunConfig
    let projectPath: String
    /// The picked worktree (`AppState.runCheckout`); nil = main checkout.
    let checkout: String?
    let store: TerminalStore
    let configStore: RunConfigStore
    let state: AppState

    var run: RunSession? {
        store.runSession(forProjectRoot: projectPath, configName: config.name, checkout: checkout)
    }

    var isLive: Bool {
        switch run?.status {
        case .starting, .running: return true
        default: return false
        }
    }

    /// The project this run belongs to (its favorites live there).
    var root: RootProject? { store.roots.first { $0.cwd == projectPath } }
    var tabID: String { RootProject.runTabID(config.name) }
    var isFavorite: Bool { root?.isFavoriteTab(tabID) ?? false }

    /// Moves the run between the Runs dropdown and the tab bar.
    func toggleFavorite() {
        guard let root else { return }
        root.setFavoriteTab(tabID, !root.isFavoriteTab(tabID))
        store.scheduleSave()
    }

    func start() {
        guard let cfg = try? configStore.read(projectRoot: projectPath, name: config.name) else { return }
        _ = try? store.startRun(projectRoot: projectPath, config: cfg, checkout: checkout)
    }

    func stop() {
        store.stopRun(projectRoot: projectPath, configName: config.name, checkout: checkout)
    }

    func restart() {
        guard let cfg = try? configStore.read(projectRoot: projectPath, name: config.name) else { return }
        store.restartRun(projectRoot: projectPath, config: cfg, checkout: checkout)
    }

    func delete() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete run configuration \(config.name)?"
        if isLive {
            alert.informativeText = "The running process will be stopped first. The configuration file will be removed from disk."
        } else {
            alert.informativeText = "The configuration file will be removed from disk."
        }
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for run in store.runSessions(forProjectRoot: projectPath, configName: config.name) {
            store.stopRun(projectRoot: projectPath, configName: config.name, checkout: run.checkoutPath)
            store.dismissRun(projectRoot: projectPath, configName: config.name, checkout: run.checkoutPath)
        }
        try? configStore.delete(projectRoot: projectPath, name: config.name)
        if isFavorite { toggleFavorite() }
        if state.selectedRunConfigName == config.name {
            state.selectRunConfig(nil)
        }
    }
}

/// Right-click items of a run configuration.
struct RunConfigMenuItems: View {
    let actions: RunConfigActions
    let ref: RunConfigRef

    var body: some View {
        Button("Run") { actions.start() }
            .disabled(actions.isLive)
        Button("Stop") { actions.stop() }
            .disabled(!actions.isLive)
        Button("Restart") { actions.restart() }
        Divider()
        FavoriteTabButton(isFavorite: actions.isFavorite) { actions.toggleFavorite() }
        Button("Edit Configuration\u{2026}") {
            actions.state.runConfigEditTarget = .edit(projectPath: actions.projectPath, configName: actions.config.name)
        }
        Button("Reveal Config File") {
            NSWorkspace.shared.activateFileViewerSelecting([ref.url])
        }
        Divider()
        Button("Delete", role: .destructive) { actions.delete() }
    }
}

/// "Add to Favorites" / "Remove from Favorites" on a terminal or run: a
/// favorite leaves its dropdown and sits with the agents in the tab bar.
struct FavoriteTabButton: View {
    let isFavorite: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(isFavorite ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: isFavorite ? "star.slash" : "star")
        }
    }
}
