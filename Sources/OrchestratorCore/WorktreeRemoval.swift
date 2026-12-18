import Foundation

/// Taking a worktree's folder off disk while programs may still be writing
/// in it. `git worktree remove --force` gives up with "Directory not empty"
/// when a file appears in a folder it is emptying, and by then it has
/// already dropped its own record of the worktree: a second `worktree
/// remove` is refused, and the branch is still there.
extension Worktrees {
    /// How long a folder that keeps filling up is retried.
    static let removalPatience: TimeInterval = 5

    /// Everything that would make git refuse the removal, checked while
    /// nothing has been closed or deleted yet: a path outside the worktree
    /// folders, a locked worktree, and (when `branch` is to be
    /// force-deleted) a branch another checkout has checked out.
    /// Spawns git; call it off the main actor.
    public static func checkRemovable(repoPath: String, worktreePath: String, deletingBranch branch: String?) throws {
        guard isRemovableWorktreePath(repoPath: repoPath, worktreePath: worktreePath) else {
            throw WTError.unsafePath(worktreePath)
        }
        // Entries whose folder is gone still hold their branch.
        _ = runGit(args: ["worktree", "prune"], cwd: repoPath)
        let list = runGit(args: ["worktree", "list", "--porcelain"], cwd: repoPath)
        guard list.exit == 0 else {
            throw WTError.gitFailed(command: "worktree list", exit: list.exit, stderr: list.stderr)
        }
        let target = URL(fileURLWithPath: worktreePath).resolvingSymlinksInPath().standardizedFileURL.path
        var current = ""
        var isTarget = false
        for line in list.stdout.split(separator: "\n") {
            if line.hasPrefix("worktree ") {
                current = String(line.dropFirst("worktree ".count))
                isTarget = URL(fileURLWithPath: current).resolvingSymlinksInPath().standardizedFileURL.path == target
            } else if isTarget, line == "locked" || line.hasPrefix("locked ") {
                throw WTError.worktreeLocked(path: worktreePath, reason: String(line.dropFirst("locked ".count)))
            } else if !isTarget, let branch, line == "branch refs/heads/\(branch)" {
                throw WTError.branchCheckedOutElsewhere(branch: branch, path: current)
            }
        }
    }

    /// Remove the worktree from git and its folder from disk. Throws
    /// `leftoverFolder` when git has let go of the worktree but the folder
    /// can't be emptied. Callers have vetted the path
    /// (`isRemovableWorktreePath`).
    static func removeWorktreeFolder(repoPath: String, worktreePath: String) throws {
        // A folder git no longer lists (pruned, or its `.git` link is gone:
        // Finder leaves a `.DS_Store` behind) is not a working tree to git,
        // and `worktree remove` refuses it with exit 128.
        if isRegisteredWorktree(repoPath: repoPath, path: worktreePath) {
            let remove = runGit(args: ["worktree", "remove", "--force", worktreePath], cwd: repoPath)
            if remove.exit == 0 { return }
            Log.info("Worktrees: worktree remove --force \(worktreePath) exit \(remove.exit): \(remove.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            if isRegisteredWorktree(repoPath: repoPath, path: worktreePath) {
                throw WTError.gitFailed(command: "worktree remove --force", exit: remove.exit, stderr: remove.stderr)
            }
        }
        let deadline = Date().addingTimeInterval(removalPatience)
        while FileManager.default.fileExists(atPath: worktreePath) {
            do {
                try FileManager.default.removeItem(atPath: worktreePath)
            } catch {
                guard Date() < deadline else {
                    // Not shown: a folder that keeps filling up comes back
                    // as "you don't have permission" (EPERM).
                    Log.info("Worktrees: deleting what is left of \(worktreePath) failed: \(error)")
                    throw WTError.leftoverFolder(worktreePath)
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }
}
