import Combine
import Foundation
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorSecurity

/// Pushes the terminal store's projects (each root's main checkout plus its
/// linked worktrees, its pinned default branch: the report is that
/// branch's, and whether it is starred: only those scan on their own) to the
/// `SecurityStore` whenever they change, and frees findings
/// whose fix agent's terminal was closed before it opened a pull request
/// (otherwise they would hold an auto-fix slot forever).
@MainActor
final class SecurityProjectsFeed {
    private let terminals: TerminalStore
    private let store: SecurityStore
    private var rootsSink: AnyCancellable?
    private var starsSink: AnyCancellable?
    private var worktreeSinks: [AnyCancellable] = []
    private var pushTask: Task<Void, Never>?
    private var sweepTimer: Timer?
    private var lastPushed: [SecurityProject] = []

    init(terminals: TerminalStore, store: SecurityStore) {
        self.terminals = terminals
        self.store = store
    }

    func start() {
        rootsSink = terminals.$roots
            .receive(on: RunLoop.main)
            .sink { [weak self] roots in self?.observe(roots) }
        // Starred projects scan on their own; the rest only on Rescan.
        starsSink = terminals.$starredProjectIDs
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.schedulePush() }
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepClosedAgents() }
        }
    }

    func currentProjects() -> [SecurityProject] {
        terminals.roots.map { root in
            SecurityProject(id: root.id, name: root.displayTitle,
                            checkouts: Self.checkouts(of: root),
                            defaultBranch: root.defaultBranch?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                            autoScan: terminals.isStarred(root.id))
        }
    }

    /// The main checkout and its code worktrees. The docs worktree (the
    /// orphan `project-docs` branch) has no history in common with main and
    /// no dependencies: its branch delta failed every pass.
    static func checkouts(of root: RootProject) -> [String] {
        [root.cwd] + root.linkedWorktrees.filter { $0.branch != ProjectDocs.branch }.map(\.path)
    }

    private func observe(_ roots: [RootProject]) {
        worktreeSinks = roots.flatMap { root in
            [
                root.$linkedWorktrees
                    .removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.schedulePush() },
                root.$defaultBranch
                    .removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.schedulePush() },
            ]
        }
        schedulePush()
    }

    /// Debounced: a burst of worktree probes becomes one push.
    private func schedulePush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            let projects = self.currentProjects()
            guard projects != self.lastPushed else { return }
            self.lastPushed = projects
            await self.store.setProjects(projects)
        }
    }

    private func sweepClosedAgents() {
        let terminals = self.terminals
        let store = self.store
        let database = store.database
        Task {
            let fixing = await Task.detached { database.findings(status: .fixing) }.value
            for finding in fixing {
                // A finding with a pull request waits for main, not for the agent.
                guard finding.prURL == nil, let session = finding.agentSessionID, terminals.findSession(session) == nil else { continue }
                await store.clearAgent(findingID: finding.id)
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
