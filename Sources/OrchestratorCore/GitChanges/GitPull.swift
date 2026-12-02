import Foundation

/// The files bar's "Pull": brings the checkout's branch up to its upstream
/// without losing what's uncommitted. Local changes (untracked files too)
/// are stashed, `git pull` runs, then the stash is popped back. Nothing is
/// ever resolved here: a conflict, from the pull or from the pop, is left in
/// the working tree for the operator (or an agent) to fix, and the stash is
/// kept whenever it couldn't be applied cleanly, so no change is lost.
/// Blocking: call it off-main.
public enum GitPull {
    public enum Outcome: Equatable, Sendable {
        /// Pulled; `restored` when stashed changes were popped back cleanly.
        case pulled(restored: Bool)
        /// The checkout has no upstream branch: nothing was touched.
        case noUpstream
        /// A merge or rebase is already in progress: nothing was touched.
        case busy
        /// The pull stopped on conflicts; the stash (if any) is still there.
        case pullConflicts(files: [String], stashKept: Bool)
        /// Pulled, but popping the stash conflicted; the stash is kept.
        case restoreConflicts(files: [String])
        /// A git step failed; `stashKept` when changes are still in the stash.
        case failed(step: String, message: String, stashKept: Bool)
    }

    public static func run(checkout: String) -> Outcome {
        func git(_ args: String...) -> Worktrees.GitResult { Worktrees.runGit(args: args, cwd: checkout) }
        func message(_ r: Worktrees.GitResult) -> String {
            let text = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "git exited \(r.exit)" : text
        }

        if git("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}").exit != 0 { return .noUpstream }
        if inProgress(checkout: checkout) { return .busy }

        let status = git("status", "--porcelain", "--untracked-files=normal")
        guard status.exit == 0 else { return .failed(step: "status", message: message(status), stashKept: false) }
        let dirty = !status.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var stashed = false
        if dirty {
            let before = git("rev-parse", "-q", "--verify", "refs/stash").stdout
            let stash = git("stash", "push", "--include-untracked", "-m", "orchestrator: before pull")
            guard stash.exit == 0 else { return .failed(step: "stash", message: message(stash), stashKept: false) }
            // `stash push` exits 0 with "No local changes to save" too: only a
            // moved stash ref means something was saved.
            stashed = git("rev-parse", "-q", "--verify", "refs/stash").stdout != before
        }

        let pull = git("pull", "--no-edit")
        if pull.exit != 0 {
            let conflicts = unmerged(checkout: checkout)
            if !conflicts.isEmpty || inProgress(checkout: checkout) {
                return .pullConflicts(files: conflicts, stashKept: stashed)
            }
            // Nothing changed (offline, diverged without a pull strategy…):
            // put the changes back where they were.
            if stashed, git("stash", "pop", "--index").exit != 0 {
                return .failed(step: "pull", message: message(pull), stashKept: git("stash", "pop").exit != 0)
            }
            return .failed(step: "pull", message: message(pull), stashKept: false)
        }

        guard stashed else { return .pulled(restored: false) }
        // `--index` keeps what was staged staged; it refuses when the index
        // can't be restored, so fall back to a plain pop.
        var pop = git("stash", "pop", "--index")
        if pop.exit != 0, unmerged(checkout: checkout).isEmpty {
            pop = git("stash", "pop")
        }
        if pop.exit == 0 { return .pulled(restored: true) }
        let conflicts = unmerged(checkout: checkout)
        if !conflicts.isEmpty { return .restoreConflicts(files: conflicts) }
        return .failed(step: "stash pop", message: message(pop), stashKept: true)
    }

    static func unmerged(checkout: String) -> [String] {
        let r = Worktrees.runGit(args: ["diff", "--name-only", "--diff-filter=U"], cwd: checkout)
        return r.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// A merge, rebase, cherry-pick or revert is underway.
    static func inProgress(checkout: String) -> Bool {
        let r = Worktrees.runGit(args: ["rev-parse", "--git-dir"], cwd: checkout)
        guard r.exit == 0 else { return false }
        var gitDir = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !gitDir.hasPrefix("/") { gitDir = (checkout as NSString).appendingPathComponent(gitDir) }
        let fm = FileManager.default
        return ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
            .contains { fm.fileExists(atPath: (gitDir as NSString).appendingPathComponent($0)) }
    }
}

public extension GitPull.Outcome {
    /// One line for the files bar. `isProblem` tints it.
    var summary: (text: String, isProblem: Bool) {
        func list(_ files: [String]) -> String {
            files.isEmpty ? "" : ": " + files.prefix(3).joined(separator: ", ") + (files.count > 3 ? " +\(files.count - 3) more" : "")
        }
        switch self {
        case .pulled(let restored):
            return (restored ? "Pulled; local changes re-applied" : "Pulled", false)
        case .noUpstream:
            return ("No upstream branch to pull from", true)
        case .busy:
            return ("A merge or rebase is in progress; finish it first", true)
        case .pullConflicts(let files, let stashKept):
            return ("Pull stopped on conflicts\(list(files))" + (stashKept ? ". Local changes kept in the stash (git stash pop after resolving)" : ""), true)
        case .restoreConflicts(let files):
            return ("Pulled, but re-applying local changes conflicted\(list(files)). The stash is kept", true)
        case .failed(let step, let message, let stashKept):
            return ("\(step) failed: \(message)" + (stashKept ? " (local changes kept in the stash)" : ""), true)
        }
    }
}
