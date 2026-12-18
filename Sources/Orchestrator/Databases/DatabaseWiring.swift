import Foundation
import OrchestratorCore
import OrchestratorDatabases

/// Connects the Databases tool window to the rest of the app: where each
/// project's saved queries live, its name, the DB agent, and the `db_*`
/// control-socket commands the agents call.
@MainActor
enum DatabaseWiring {
    /// The agent file and the terminal name of a project's DB agent.
    static let agentName = "orc-db"
    static let agentTitle = "DB agent"

    /// Set by `makeHandlers`: the server that delivers "Send to DB agent"
    /// text into an open agent's channel.
    private static weak var control: ControlServer?
    /// Set by `configure`: the store whose workspaces hold the agent panel.
    private static weak var store: DatabaseExplorerStore?

    /// Opens the DB agent's panel on the project's Databases page (a reveal
    /// of the agent from a notification lands there, never on a tab).
    static func showAgentPanel(projectID: UUID) {
        store?.workspace(for: projectID).agentPanelOpen = true
    }

    static func configure(_ databases: DatabaseExplorerStore, terminals: TerminalStore) {
        store = databases
        databases.projectRoot = { [weak terminals] id in terminals?.findRoot(id)?.cwd }
        databases.projectName = { [weak terminals] id in terminals?.findRoot(id).map { $0.customTitle ?? $0.autoTitle } }
        // Both open the agent in the panel beside the Databases page; the
        // project's selection stays on Databases.
        databases.openDBAgent = { [weak terminals, weak databases] projectID in
            guard let terminals, let root = terminals.findRoot(projectID) else { return }
            databases?.workspace(for: projectID).agentPanelOpen = true
            startDBAgent(root: root, terminals: terminals)
        }
        databases.sendToDBAgent = { [weak terminals, weak databases] projectID, text in
            guard let terminals, let root = terminals.findRoot(projectID) else { return }
            databases?.workspace(for: projectID).agentPanelOpen = true
            startDBAgent(root: root, terminals: terminals, message: text)
        }
    }

    static func makeHandlers(_ databases: DatabaseExplorerStore, terminals: TerminalStore, server: ControlServer? = nil) -> DatabaseCommandHandlers? {
        if let server { control = server }
        let hooks = DatabaseHandlerHooks(
            callerName: { [weak terminals] id in terminals?.findSession(id)?.displayTitle },
            callerCwd: { [weak terminals] id in terminals?.findSession(id)?.cwd },
            findProject: { [weak terminals] text in
                guard let terminals else { return nil }
                if let id = UUID(uuidString: text) { return terminals.findRoot(id)?.id }
                return terminals.roots.first { ($0.customTitle ?? $0.autoTitle).caseInsensitiveCompare(text) == .orderedSame }?.id
            },
            projectNames: { [weak terminals] in terminals?.roots.map { $0.customTitle ?? $0.autoTitle } ?? [] }
        )
        return DatabaseControlHandlers.make(store: databases, hooks: hooks,
                                            extra: DatabaseFindingsCommands.handlers(store: databases))
    }

    /// The project's DB agent, starting one (a Claude child of the root on
    /// `orc-db`, named "DB agent") when none is open. Never selects it: it
    /// lives only in the Databases page's panel (`DBAgentPanel`); the
    /// workspace never shows it (`TerminalSession.isLibraryAgent`). `message` goes to it: as
    /// the first prompt of a new one, as a channel message to an open one.
    @discardableResult
    static func startDBAgent(root: RootProject, terminals: TerminalStore, message: String? = nil) -> TerminalSession {
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = existingAgent(in: root.children) {
            if let text, !text.isEmpty {
                if control?.deliverFromApp(projectID: root.id, to: existing.id, fromLabel: "operator", type: "task", content: text) == nil {
                    Log.info("databases: could not deliver to the DB agent (no control server)")
                }
            }
            return existing
        }
        let agentFile = (root.cwd as NSString).appendingPathComponent(".claude/agents/\(agentName).md")
        if !FileManager.default.fileExists(atPath: agentFile) {
            _ = ProjectInitializer.initialize(projectRoot: root.cwd)
        }
        let agent = FileManager.default.fileExists(atPath: agentFile) ? agentName : nil
        return terminals.addClaudeChild(ofRoot: root, customTitle: agentTitle, agent: agent,
                                        firstPrompt: text?.isEmpty == false ? text : nil, autoSelect: false)
    }

    /// The first terminal running `orc-db`, depth first.
    static func existingAgent(in sessions: [TerminalSession]) -> TerminalSession? {
        for s in sessions {
            if s.agent == agentName, s.isClaudeTerminal { return s }
            if let hit = existingAgent(in: s.children) { return hit }
        }
        return nil
    }
}
