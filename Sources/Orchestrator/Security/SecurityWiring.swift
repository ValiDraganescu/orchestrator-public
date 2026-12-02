import Foundation
import OrchestratorCore
import OrchestratorSecurity
import OrchestratorShared

/// Boot-time wiring of CVE Watch: the one `SecurityStore` (engine, feeds,
/// inventory, alerts, fix agents), its `cve_*` control handlers and its Doctor
/// checks. `OrchestratorApp` calls `boot(terminals:)` once, then
/// `makeHandlers` / `doctorChecks` from the control-server and Doctor setup.
@MainActor
enum SecurityWiring {
    /// `security.sqlite`, opened once. When the real file cannot be opened the
    /// store runs on a throwaway copy in the temp folder so the UI still works;
    /// the error is logged and the real file is left untouched.
    nonisolated static let database: SecurityDatabase? = {
        do {
            return try SecurityDatabase(at: SecurityDatabase.defaultURL)
        } catch {
            Log.info("security: could not open security.sqlite — \(error.localizedDescription)")
            let fallback = FileManager.default.temporaryDirectory
                .appendingPathComponent("orchestrator-security-fallback.sqlite")
            return try? SecurityDatabase(at: fallback)
        }
    }()

    private static var storage: SecurityStore?
    private static var projectsFeed: SecurityProjectsFeed?

    /// The app's one store (nil only when not even the fallback database opened).
    static var store: SecurityStore? {
        if let storage { return storage }
        guard let database else { return nil }
        let made = SecurityStore.make(
            database: database,
            inventory: LiveInventoryProvider(),
            alerts: SecurityAlertDelivery(),
            launcher: SecurityAgentLauncher(),
            pullRequests: GitHubPullRequestStates(),
            nvdAPIKey: { Secrets.get(.nvdAPIKey) })
        storage = made
        return made
    }

    /// Starts the engine and keeps its project list in step with the
    /// terminal store's roots and their worktrees.
    static func boot(terminals: TerminalStore) {
        guard projectsFeed == nil, let store else { return }
        SecurityAgentLauncher.terminals = terminals
        SecurityBranchAgents.terminals = terminals
        SecurityAlertDelivery.registerCategories()
        let feed = SecurityProjectsFeed(terminals: terminals, store: store)
        projectsFeed = feed
        Task {
            await store.setProjects(feed.currentProjects())
            await store.start()
            feed.start()
        }
    }

    static func makeHandlers(store terminals: TerminalStore) -> SecurityCommandHandlers? {
        guard let database, let store else { return nil }
        let hooks = store.handlerHooks(
            callerCwd: { sessionID in terminals.findSession(sessionID)?.cwd },
            projectCheckouts: { projectID in
                guard let root = terminals.findRoot(projectID) else { return [] }
                return [root.cwd] + root.linkedWorktrees.map(\.path)
            })
        return SecurityControlHandlers.make(database: database, hooks: hooks)
    }

    /// The control server, once started: CVE Watch's channel messages to
    /// the agents of a checkout go through it.
    static func attachControlPlane(_ control: ControlServer) {
        SecurityBranchAgents.control = control
    }

    static func doctorChecks() -> [DoctorCheck] {
        store?.doctorChecks() ?? SecurityDoctorChecks.all(database: { database })
    }

    /// A notification click: open the project's Security page on that finding.
    /// Set by the UI layer (it owns `ProjectSelection.security`); until then a
    /// click lands on the project.
    static var revealFinding: ((_ findingID: String, _ projectID: UUID?) -> Void)?
    /// A branch notification click: the project's Security page on that
    /// checkout's delta; `brief` (the Copy action) goes to the clipboard first.
    static var revealBranch: ((_ checkout: String, _ projectID: UUID?, _ brief: String?) -> Void)?
    /// A new-releases notification click: the project's Security page on
    /// its Outdated view.
    static var revealOutdated: ((_ projectID: UUID) -> Void)?
}
