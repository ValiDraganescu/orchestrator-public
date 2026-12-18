import Foundation

/// `remove_worktree`: an agent (a manager that merged its worker's branch)
/// removes a worker's worktree and, optionally, its branch. Unlike the
/// cleanup sheet it never discards work: it refuses the main checkout, a
/// path git doesn't list, uncommitted changes, and (with `merged_into`) a
/// branch that isn't merged; the branch goes with `git branch -d`, never
/// `-D`.
extension Worktrees {
    /// Why `remove_worktree` refused. `code` is the result's `error`.
    public enum AgentRemovalRefusal: Error, Equatable, Sendable {
        case notAWorktree(String)
        case mainCheckout(String)
        case dirty(String)
        case notMerged(String)
        case removeFailed(String)

        public var code: String {
            switch self {
            case .notAWorktree: return "not_a_worktree"
            case .mainCheckout: return "main_checkout"
            case .dirty: return "dirty"
            case .notMerged: return "not_merged"
            case .removeFailed: return "remove_failed"
            }
        }

        public var message: String {
            switch self {
            case .notAWorktree(let m), .mainCheckout(let m), .dirty(let m), .notMerged(let m), .removeFailed(let m):
                return m
            }
        }
    }

    /// The worktree `remove_worktree` is about to remove, as git lists it.
    public struct AgentRemovalPlan: Equatable, Sendable {
        /// The path as `git worktree list` prints it.
        public let path: String
        /// Short branch name; nil on a detached HEAD.
        public let branch: String?
        /// The commit checked out there.
        public let head: String
    }

    /// One entry of `git worktree list --porcelain`.
    struct ListedWorktree {
        var path: String
        var head = ""
        var branch: String?
        var locked: String?
    }

    static func listedWorktrees(_ porcelain: String) -> [ListedWorktree] {
        var out: [ListedWorktree] = []
        for raw in porcelain.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("worktree ") {
                out.append(ListedWorktree(path: String(line.dropFirst("worktree ".count))))
            } else if !out.isEmpty, line.hasPrefix("HEAD ") {
                out[out.count - 1].head = String(line.dropFirst("HEAD ".count))
            } else if !out.isEmpty, line.hasPrefix("branch refs/heads/") {
                out[out.count - 1].branch = String(line.dropFirst("branch refs/heads/".count))
            } else if !out.isEmpty, line == "locked" || line.hasPrefix("locked ") {
                out[out.count - 1].locked = String(line.dropFirst("locked".count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }

    /// A path as the file system names it (`realpath(3)`, which keeps
    /// `/private`), so git's paths and the caller's compare equal.
    static func canonicalPath(_ path: String) -> String {
        let standard = WorktreeTeamGrouping.normalize(path)
        guard let resolved = realpath(standard, nil) else { return standard }
        defer { free(resolved) }
        return WorktreeTeamGrouping.normalize(String(cString: resolved))
    }

    /// Everything that makes `remove_worktree` refuse, checked before
    /// anything is closed or deleted. Spawns git; never on the main actor.
    public static func planAgentRemoval(
        repoPath: String,
        worktreePath: String,
        mergedInto: String?
    ) -> Result<AgentRemovalPlan, AgentRemovalRefusal> {
        let target = canonicalPath(worktreePath)
        if target == canonicalPath(repoPath) {
            return .failure(.mainCheckout("\(worktreePath) is the project's main checkout; only linked worktrees can be removed."))
        }
        // Entries whose folder is gone still hold their branch.
        _ = runGit(args: ["worktree", "prune"], cwd: repoPath)
        let list = runGit(args: ["worktree", "list", "--porcelain"], cwd: repoPath)
        guard list.exit == 0 else {
            return .failure(.removeFailed("git worktree list failed: \(list.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        let listed = listedWorktrees(list.stdout)
        if let main = listed.first, canonicalPath(main.path) == target {
            return .failure(.mainCheckout("\(worktreePath) is the project's main checkout; only linked worktrees can be removed."))
        }
        guard let entry = listed.dropFirst().first(where: { canonicalPath($0.path) == target }) else {
            return .failure(.notAWorktree("\(worktreePath) is not a worktree of this project (git worktree list doesn't name it)."))
        }
        guard isRemovableWorktreePath(repoPath: repoPath, worktreePath: entry.path) else {
            let project = (repoPath as NSString).lastPathComponent
            return .failure(.notAWorktree("\(worktreePath) is outside \(project)-worktrees/ and .claude/worktrees/, the folders worktrees are removed from; the user removes this one by hand."))
        }
        if let reason = entry.locked {
            return .failure(.removeFailed("\(worktreePath) is locked\(reason.isEmpty ? "" : " (\(reason))"); git worktree unlock it first."))
        }

        // Uncommitted work. Untracked `.claude/` files are the agents and
        // skills create_worktree mirrored in; they don't count.
        let status = runGit(args: ["status", "--porcelain"], cwd: entry.path)
        guard status.exit == 0 else {
            return .failure(.removeFailed("git status failed in \(worktreePath): \(status.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        let dirt = dirtyEntries(porcelain: status.stdout)
        if !dirt.isEmpty {
            let shown = dirt.prefix(10).joined(separator: "\n")
            let more = dirt.count > 10 ? "\n… and \(dirt.count - 10) more" : ""
            return .failure(.dirty("\(worktreePath) has uncommitted changes; commit or discard them first:\n\(shown)\(more)"))
        }

        let plan = AgentRemovalPlan(path: entry.path, branch: entry.branch, head: entry.head)
        guard let mergedInto else { return .success(plan) }
        let tip = plan.branch.map { "refs/heads/\($0)" } ?? plan.head
        let name = plan.branch ?? String(plan.head.prefix(12))
        let into = runGit(args: ["rev-parse", "--verify", "--quiet", "\(mergedInto)^{commit}"], cwd: repoPath)
        guard into.exit == 0 else {
            return .failure(.notMerged("'\(mergedInto)' doesn't name a branch or commit, so \(name) can't be shown to be merged into it."))
        }
        let ancestor = runGit(args: ["merge-base", "--is-ancestor", tip, mergedInto], cwd: repoPath)
        switch ancestor.exit {
        case 0:
            return .success(plan)
        case 1:
            let count = runGit(args: ["rev-list", "--count", "\(mergedInto)..\(tip)"], cwd: repoPath).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.notMerged("\(name) has \(count.isEmpty ? "commits" : "\(count) commit\(count == "1" ? "" : "s")") that \(mergedInto) doesn't contain; merge it first."))
        default:
            return .failure(.removeFailed("git merge-base --is-ancestor failed: \(ancestor.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    /// What `removeAgentWorktree` did.
    public struct AgentRemoval: Sendable {
        /// Git let go of the worktree but something kept writing in its
        /// folder, which is still on disk.
        public var folderLeftBehind = false
        public var branchDeleted = false
        /// Why `git branch -d` refused (not fully merged where it ran).
        public var branchError: String?
    }

    /// Removes the worktree `plan` names (checked clean by
    /// `planAgentRemoval` and checked again here, after its terminals
    /// stopped), then, when `deleteBranch`, its branch with `git branch -d`
    /// run in `branchCheckout`: git deletes a branch with no upstream only
    /// when that checkout's HEAD contains it. Spawns git; never on main.
    public static func removeAgentWorktree(
        repoPath: String,
        plan: AgentRemovalPlan,
        deleteBranch: Bool,
        branchCheckout: String
    ) -> Result<AgentRemoval, AgentRemovalRefusal> {
        // A worker that wrote one more file before it stopped.
        let status = runGit(args: ["status", "--porcelain"], cwd: plan.path)
        if status.exit == 0, !dirtyEntries(porcelain: status.stdout).isEmpty {
            return .failure(.dirty("\(plan.path) got uncommitted changes while its terminals were closing; nothing was removed. Commit or discard them, then call remove_worktree again."))
        }
        var done = AgentRemoval()
        do {
            // Forced only past what is left after the clean check: ignored
            // build output and the mirrored `.claude/` files.
            try removeWorktreeFolder(repoPath: repoPath, worktreePath: plan.path)
        } catch WTError.leftoverFolder {
            done.folderLeftBehind = true
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .failure(.removeFailed(detail))
        }
        if deleteBranch, let branch = plan.branch {
            let del = runGit(args: ["branch", "-d", branch], cwd: branchCheckout)
            if del.exit == 0 {
                done.branchDeleted = true
            } else {
                done.branchError = del.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return .success(done)
    }
}
