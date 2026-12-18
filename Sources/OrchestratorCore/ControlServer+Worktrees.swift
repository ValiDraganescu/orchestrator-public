import Foundation
import OrchestratorShared

/// `remove_worktree` and `project_settings`: what a manager agent needs to
/// integrate a worker's branch into its own (the `orc-delegate` skill's
/// `merge-into-manager` path). `create_worktree` is in `ControlServer.swift`.
extension ControlServer {
    /// Removes a linked worktree of the caller's project and, with
    /// `delete_branch`, its branch (`git branch -d`). Refuses, with
    /// `{ error, message }`, the main checkout (`main_checkout`), a path git
    /// doesn't list or that is outside the worktree folders
    /// (`not_a_worktree`), uncommitted changes (`dirty`), a branch not
    /// contained in `merged_into` (`not_merged`) and anything git or the
    /// caller's own place in it stops (`remove_failed`). What runs in the
    /// worktree is stopped first, the way the cleanup sheet does it, and
    /// what `create_worktree` recorded for it (owner, color, tab order) goes.
    @MainActor
    func removeWorktree(req: Request, connection: ClientConnection) async throws -> AnyCodable? {
        guard let root = store.findRoot(connection.projectID) else {
            throw CommandError("project not open: \(connection.projectID)")
        }
        guard let raw = req.args?["worktree_path"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw CommandError("worktree_path required")
        }
        let path = (raw as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else {
            return Self.worktreeError("not_a_worktree", "worktree_path must be an absolute path (create_worktree's worktree_path).")
        }
        let deleteBranch = req.args?["delete_branch"]?.bool == true
        let mergedInto = req.args?["merged_into"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let caller = argUUID(req, "session_id").flatMap { findInProject($0, projectID: connection.projectID) }
        let repo = root.cwd

        let planned = await Task.detached {
            Worktrees.planAgentRemoval(repoPath: repo, worktreePath: path, mergedInto: mergedInto)
        }.value
        let plan: Worktrees.AgentRemovalPlan
        switch planned {
        case .failure(let refusal): return Self.worktreeError(refusal.code, refusal.message)
        case .success(let p): plan = p
        }

        // Closing the worktree's terminals would close the caller with them.
        let closing = root.sessions(inWorktree: plan.path)
        if let caller, closing.contains(where: { $0.id == caller.id || $0.hasDescendant(caller.id) }) {
            return Self.worktreeError("remove_failed", "You are working in \(plan.path) (or under a terminal that is); remove it from another checkout.")
        }
        guard let stopWork = stopWorktreeWork else {
            throw CommandError("remove_worktree isn't available in this build")
        }
        let target = WorktreeCleanupTarget(worktreePath: plan.path, branch: plan.branch, rootPath: root.cwd)
        let closedTerminals = closing.reduce(0) { $0 + 1 + $1.descendantCount }
        await stopWork(target)

        // `git branch -d` deletes a branch with no upstream only when the
        // HEAD where it runs contains it: run it where `merged_into` is
        // checked out, else in the caller's checkout.
        let callerCheckout = caller.map { root.checkoutKey(of: $0) } ?? repo
        let removed = await Task.detached { () -> Result<Worktrees.AgentRemoval, Worktrees.AgentRemovalRefusal> in
            let branchCheckout = mergedInto.flatMap { Worktrees.checkoutPath(of: $0, repoPath: repo) } ?? callerCheckout
            return Worktrees.removeAgentWorktree(repoPath: repo, plan: plan, deleteBranch: deleteBranch, branchCheckout: branchCheckout)
        }.value

        let done: Worktrees.AgentRemoval
        switch removed {
        case .failure(let refusal):
            worktreeRemoved?(target)
            return Self.worktreeError(refusal.code, refusal.message)
        case .success(let d): done = d
        }

        // What create_worktree recorded for it.
        let key = WorktreeTeamGrouping.normalize(plan.path)
        root.worktreeOwners.removeValue(forKey: key)
        root.worktreeColors.removeValue(forKey: key)
        root.worktreeOrder.removeAll { $0 == key }
        worktreeRemoved?(target)
        store.scheduleSave()
        Log.info("remove_worktree: removed \(plan.path) (branch \(plan.branch ?? "detached"), deleted: \(done.branchDeleted))")

        var result: [String: Any] = [
            "removed_worktree": plan.path,
            "branch": plan.branch ?? NSNull(),
            "branch_deleted": done.branchDeleted,
            "closed_terminals": closedTerminals,
            "folder_left_behind": done.folderLeftBehind,
        ]
        if let mergedInto { result["merged_into"] = mergedInto }
        if let error = done.branchError {
            result["branch_error"] = "The worktree is gone, but git branch -d refused: \(error)"
        } else if deleteBranch, plan.branch == nil {
            result["branch_error"] = "The worktree was on a detached HEAD: there was no branch to delete."
        }
        if done.folderLeftBehind {
            result["note"] = "git let go of the worktree, but a program outside Orchestrator kept writing in its folder, which is still on disk."
        }
        return AnyCodable(result)
    }

    /// The caller's project settings agents read: `worker_integration`
    /// (`handoff` | `merge-into-manager`) and the default branch. Passing
    /// `worker_integration` sets it (the user asked the agent to).
    @MainActor
    func projectSettings(req: Request, connection: ClientConnection) throws -> AnyCodable? {
        guard let root = store.findRoot(connection.projectID) else {
            throw CommandError("project not open: \(connection.projectID)")
        }
        if let raw = req.args?["worker_integration"]?.string, !raw.isEmpty {
            guard let value = WorkerIntegration(rawValue: raw) else {
                throw CommandError("worker_integration must be one of: \(WorkerIntegration.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            if root.workerIntegration != value {
                root.workerIntegration = value
                store.scheduleSave()
            }
        }
        let result: [String: Any] = [
            "project_root": root.cwd,
            "worker_integration": root.workerIntegration.rawValue,
            "default_branch": root.defaultBranch ?? NSNull(),
        ]
        return AnyCodable(result)
    }
}

private extension TerminalSession {
    func hasDescendant(_ id: UUID) -> Bool {
        children.contains { $0.id == id || $0.hasDescendant(id) }
    }

    var descendantCount: Int {
        children.reduce(0) { $0 + 1 + $1.descendantCount }
    }
}
