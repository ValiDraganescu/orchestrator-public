import Foundation
import OrchestratorCore

/// Lets the control server's `remove_worktree` (an agent removing its
/// worker's worktree) stop and tidy up a worktree the way the cleanup sheet
/// does (`WorktreeActions`): terminals, runs and language servers closed
/// before the folder goes, the lists and the picker's scope after.
@MainActor
enum WorktreeControlWiring {
    static func install(on server: ControlServer, store: TerminalStore) {
        server.stopWorktreeWork = { target in
            await WorktreeActions.stopWork(in: target, store: store, state: window(showing: target, store: store))
        }
        server.worktreeRemoved = { target in
            WorktreeActions.finish(target, store: store, state: window(showing: target, store: store))
        }
    }

    /// The window on the worktree's project, if one shows it; without one
    /// the project's own navigation record is updated.
    private static func window(showing target: WorktreeCleanupTarget, store: TerminalStore) -> AppState? {
        guard let root = store.roots.first(where: { $0.cwd == target.rootPath }) else { return nil }
        return WindowStates.shared.all.first { $0.selectedRootID == root.id }
    }
}
