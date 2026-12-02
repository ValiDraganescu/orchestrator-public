import AppKit
import OrchestratorCore
import OrchestratorCodeIntel

/// What the worktree picker's menu and the cleanup sheet share: deleting a
/// worktree and tidying up after one is gone (its terminals, the branch
/// caches, the picker's scope).
@MainActor
enum WorktreeActions {
    /// Asks before force-removing the worktree and its branch. Names the
    /// terminals that close with it.
    static func confirmDeleteWithoutMerging(_ target: WorktreeCleanupTarget, sessions: Int) -> Bool {
        guard let branch = target.branch else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete worktree without merging?"
        let closing = sessions == 0 ? "" :
            "\n  \u{2022} Close the \(sessions == 1 ? "terminal" : "\(sessions) terminals") working in it"
        alert.informativeText = """
            This will:
              \u{2022} Force-remove the worktree at \(target.worktreePath)
              \u{2022} Force-delete the branch \(branch)\(closing)

            Any uncommitted changes in the worktree will be lost. Commits on the branch will be unreachable from any other branch (recoverable from `git reflog` for ~30 days, but not in the branch list).

            This cannot be undone from within Orchestrator.
            """
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Force-removes the worktree and its branch off the main thread, then
    /// `finish`es. `completion` gets the error message, or nil on success.
    static func deleteWithoutMerging(
        _ target: WorktreeCleanupTarget,
        store: TerminalStore,
        state: AppState,
        completion: @escaping @MainActor (String?) -> Void
    ) {
        guard let branch = target.branch else {
            completion("This worktree has no branch (detached HEAD).")
            return
        }
        let snapshot = (repo: target.rootPath, wt: target.worktreePath, branch: branch)
        Task.detached {
            do {
                try Worktrees.removeWithoutMerge(
                    repoPath: snapshot.repo,
                    worktreePath: snapshot.wt,
                    branch: snapshot.branch
                )
                await MainActor.run {
                    finish(target, store: store, state: state)
                    completion(nil)
                }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run { completion(msg) }
            }
        }
    }

    /// After the worktree is gone: close the terminals that worked in it,
    /// refresh the project's branch and worktree lists, and move the
    /// picker off the removed worktree.
    static func finish(_ target: WorktreeCleanupTarget, store: TerminalStore, state: AppState) {
        guard let root = store.roots.first(where: { $0.cwd == target.rootPath }) else { return }
        for session in root.sessions(inWorktree: target.worktreePath) {
            // Clear the selection BEFORE `store.remove` so the detail pane
            // unmounts in the same tick (see `ProjectSpawnActions.close`).
            if let selected = root.navigation.sessionID,
               selected == session.id || session.contains(selected) {
                if state.selectedRootID == root.id {
                    state.selectTerminalSession(nil)
                } else {
                    root.navigation.selection = nil
                }
            }
            store.remove(session)
        }
        if root.navigation.worktreeScope == .worktree(path: target.id) {
            if state.selectedRootID == root.id {
                state.worktreeScope = .main
            } else {
                root.navigation.worktreeScope = .main
            }
        }
        // Its language servers and index go with it.
        CodeWorkspaces.shared.forget(target.worktreePath)
        root.refreshLocalBranches()
        root.refreshLinkedWorktrees()
        store.scheduleSave()
    }

    /// A worktree removed outside Orchestrator (an agent's `git worktree
    /// remove`, `rm -rf`) is tidied up as if cleaned up here: its terminals
    /// close and its tab goes away.
    static func dropVanishedWorktrees(of root: RootProject, store: TerminalStore, state: AppState) {
        for path in root.vanishedWorktreePaths() {
            Log.info("WorktreeActions: \(path) no longer exists, closing its terminals")
            finish(WorktreeCleanupTarget(worktreePath: path, branch: nil, rootPath: root.cwd), store: store, state: state)
        }
    }

    static func reportFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Worktree cleanup failed"
        alert.informativeText = message
        alert.runModal()
    }
}

private extension TerminalSession {
    func contains(_ id: UUID) -> Bool {
        children.contains { $0.id == id || $0.contains(id) }
    }
}
