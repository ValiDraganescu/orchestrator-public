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

    /// Why a cleanup failed, and whether the worktree is gone all the same
    /// (only its folder, its branch or the remote branch is left).
    struct Failure {
        let message: String
        let worktreeGone: Bool
    }

    /// Closes what runs in the worktree, then force-removes it and its
    /// branch off the main thread, then `finish`es. What git would refuse is
    /// checked first, so a refusal closes nothing. `completion` gets nil on
    /// success.
    static func deleteWithoutMerging(
        _ target: WorktreeCleanupTarget,
        store: TerminalStore,
        state: AppState,
        completion: @escaping @MainActor (Failure?) -> Void
    ) {
        guard let branch = target.branch else {
            completion(Failure(message: "This worktree has no branch (detached HEAD).", worktreeGone: false))
            return
        }
        let (repo, path) = (target.rootPath, target.worktreePath)
        Task { @MainActor in
            do {
                try await Task.detached {
                    try Worktrees.checkRemovable(repoPath: repo, worktreePath: path, deletingBranch: branch)
                }.value
                await stopWork(in: target, store: store, state: state)
                try await Task.detached {
                    try Worktrees.removeWithoutMerge(repoPath: repo, worktreePath: path, branch: branch)
                }.value
                finish(target, store: store, state: state)
                completion(nil)
            } catch {
                completion(failed(error, target: target, store: store, state: state))
            }
        }
    }

    /// Closes the worktree's terminals, runs and language servers and waits
    /// for their processes to exit. Deleting the folder under them fails as
    /// soon as one writes a file ("Directory not empty").
    static func stopWork(in target: WorktreeCleanupTarget, store: TerminalStore, state: AppState?) async {
        guard let root = store.roots.first(where: { $0.cwd == target.rootPath }) else { return }
        let processes = store.processes(inWorktree: target.worktreePath, of: root)
        closeWork(in: target, root: root, store: store, state: state)
        if await !ProcessTree.waitForExit(of: processes) {
            Log.info("WorktreeActions: some processes of \(target.worktreePath) are still running, deleting it anyway")
        }
    }

    /// Logs a failed cleanup and brings the project's lists up to date with
    /// what it did get done.
    static func failed(_ error: Error, target: WorktreeCleanupTarget, store: TerminalStore, state: AppState) -> Failure {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        Log.info("WorktreeActions: cleanup of \(target.worktreePath) failed: \(message)")
        var gone = !FileManager.default.fileExists(atPath: target.worktreePath)
        if case Worktrees.WTError.leftoverFolder = error { gone = true }
        if gone {
            finish(target, store: store, state: state)
        } else if let root = store.roots.first(where: { $0.cwd == target.rootPath }) {
            root.refreshLocalBranches()
            root.refreshLinkedWorktrees()
        }
        return Failure(message: message, worktreeGone: gone)
    }

    /// After the worktree is gone: close whatever still works in it,
    /// refresh the project's branch and worktree lists, and move the
    /// picker off the removed worktree.
    static func finish(_ target: WorktreeCleanupTarget, store: TerminalStore, state: AppState?) {
        guard let root = store.roots.first(where: { $0.cwd == target.rootPath }) else { return }
        closeWork(in: target, root: root, store: store, state: state)
        if root.navigation.worktreeScope == .worktree(path: target.id) {
            if let state, state.selectedRootID == root.id {
                state.worktreeScope = .main
            } else {
                root.navigation.worktreeScope = .main
            }
        }
        root.refreshLocalBranches()
        root.refreshLinkedWorktrees()
        store.scheduleSave()
    }

    private static func closeWork(in target: WorktreeCleanupTarget, root: RootProject, store: TerminalStore, state: AppState?) {
        for session in root.sessions(inWorktree: target.worktreePath) {
            // Clear the selection BEFORE `store.remove` so the detail pane
            // unmounts in the same tick (see `ProjectSpawnActions.close`).
            if let selected = root.navigation.sessionID,
               selected == session.id || session.contains(selected) {
                if let state, state.selectedRootID == root.id {
                    state.selectTerminalSession(nil)
                } else {
                    root.navigation.selection = nil
                }
            }
            store.remove(session)
        }
        store.dismissRuns(inWorktree: target.worktreePath, of: root)
        // Its language servers and index go with it.
        CodeWorkspaces.shared.forget(target.worktreePath)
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
