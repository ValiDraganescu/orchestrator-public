import Foundation

/// What `Worktrees.syncBranchFromRemote` did to the branch a new worktree
/// forks from.
public enum BranchSync: Equatable, Sendable {
    /// No remote to sync against: no remotes, a branch with no upstream
    /// that the remote has never had (a local manager branch), or the
    /// remote has no such branch.
    case noRemote
    case upToDate(remoteRef: String)
    /// The local branch moved to the remote's tip.
    case fastForwarded(remoteRef: String, commits: Int)
    /// Local has commits the remote lacks, and none missing: nothing to pull.
    case localAhead(remoteRef: String, commits: Int)
    /// Both sides have commits: the local branch is left alone.
    case diverged(remoteRef: String, ahead: Int, behind: Int)
    /// Behind, but the fast-forward was refused (the branch is checked out
    /// with uncommitted changes in the way).
    case blocked(remoteRef: String, behind: Int, detail: String)
    case fetchFailed(remote: String, detail: String)

    /// The branch now matches or contains the remote: fork without asking.
    public var isCurrent: Bool {
        switch self {
        case .noRemote, .upToDate, .fastForwarded, .localAhead: return true
        case .diverged, .blocked, .fetchFailed: return false
        }
    }

    /// A stable name for `create_worktree`'s `base_sync`, which callers
    /// branch on (the sentence is `base_sync_message`).
    public var code: String {
        switch self {
        case .noRemote: return "no_upstream"
        case .upToDate: return "up_to_date"
        case .fastForwarded: return "fast_forwarded"
        case .localAhead: return "local_ahead"
        case .diverged: return "diverged"
        case .blocked: return "blocked"
        case .fetchFailed: return "fetch_failed"
        }
    }

    /// One line for the spawn sheet.
    public func message(branch: String) -> String {
        switch self {
        case .noRemote:
            return "\(branch) has no remote branch — forked from the local one."
        case .upToDate(let ref):
            return "\(branch) is up to date with \(ref)."
        case .fastForwarded(let ref, let n):
            return "Pulled \(n) commit\(n == 1 ? "" : "s") from \(ref) into \(branch)."
        case .localAhead(let ref, let n):
            return "\(branch) is \(n) commit\(n == 1 ? "" : "s") ahead of \(ref) (not pushed)."
        case .diverged(let ref, let ahead, let behind):
            return "\(branch) has diverged from \(ref) (\(ahead) local, \(behind) remote commits) — pull or rebase it first, or fork from the local branch anyway."
        case .blocked(let ref, let behind, let detail):
            return "\(branch) is \(behind) commit\(behind == 1 ? "" : "s") behind \(ref) but couldn't be fast-forwarded: \(detail)"
        case .fetchFailed(let remote, let detail):
            return "Couldn't fetch from \(remote): \(detail)"
        }
    }
}

extension Worktrees {
    /// Bring local `branch` up to date with its remote before a worktree
    /// forks from it: fetch, then fast-forward only — never a merge,
    /// rebase or reset, so local commits are never lost.
    ///
    /// The remote branch is the configured upstream; failing that, the
    /// same-named branch on `origin` (or on the only remote). A branch
    /// checked out somewhere (usually the main checkout) is fast-forwarded
    /// in that working tree (`merge --ff-only`, which git refuses when an
    /// uncommitted change is in the way); otherwise its ref moves directly.
    ///
    /// Spawns git and touches the network: never on the main actor.
    public static func syncBranchFromRemote(repoPath: String, branch: String) -> BranchSync {
        guard let (remote, remoteBranch) = remoteBranch(of: branch, repoPath: repoPath) else { return .noRemote }
        let remoteRef = "\(remote)/\(remoteBranch)"
        let trackingRef = "refs/remotes/\(remote)/\(remoteBranch)"

        let fetch = runGit(args: ["fetch", "--no-tags", remote, "+refs/heads/\(remoteBranch):\(trackingRef)"], cwd: repoPath)
        if fetch.exit != 0 {
            let err = fetch.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if err.contains("couldn't find remote ref") { return .noRemote }
            return .fetchFailed(remote: remote, detail: lastLine(err))
        }

        let counts = runGit(args: ["rev-list", "--left-right", "--count", "refs/heads/\(branch)...\(trackingRef)"], cwd: repoPath)
        let parts = counts.stdout.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.exit == 0, parts.count == 2 else {
            return .fetchFailed(remote: remote, detail: lastLine(counts.stderr))
        }
        let (ahead, behind) = (parts[0], parts[1])
        if behind == 0 { return ahead == 0 ? .upToDate(remoteRef: remoteRef) : .localAhead(remoteRef: remoteRef, commits: ahead) }
        if ahead > 0 { return .diverged(remoteRef: remoteRef, ahead: ahead, behind: behind) }

        if let checkout = checkoutPath(of: branch, repoPath: repoPath) {
            let merge = runGit(args: ["merge", "--ff-only", "--quiet", trackingRef], cwd: checkout)
            if merge.exit != 0 {
                let detail = lastLine(merge.stderr.isEmpty ? merge.stdout : merge.stderr)
                return .blocked(remoteRef: remoteRef, behind: behind, detail: detail)
            }
        } else {
            let old = runGit(args: ["rev-parse", "refs/heads/\(branch)"], cwd: repoPath).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let move = runGit(args: ["update-ref", "-m", "orchestrator: fast-forward to \(remoteRef)",
                                     "refs/heads/\(branch)", trackingRef, old], cwd: repoPath)
            if move.exit != 0 {
                return .blocked(remoteRef: remoteRef, behind: behind, detail: lastLine(move.stderr))
            }
        }
        return .fastForwarded(remoteRef: remoteRef, commits: behind)
    }

    /// (remote, branch on that remote) for local `branch`: its upstream,
    /// else the same name on `origin` or the only remote, when that remote
    /// is known to have it (a remote-tracking ref exists). Nil otherwise: a
    /// local branch nobody pushed (a manager's own branch) is forked as it
    /// is, without a fetch that could only fail.
    static func remoteBranch(of branch: String, repoPath: String) -> (String, String)? {
        let remote = runGit(args: ["config", "--get", "branch.\(branch).remote"], cwd: repoPath).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let merge = runGit(args: ["config", "--get", "branch.\(branch).merge"], cwd: repoPath).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "." is a local upstream: nothing remote to pull.
        if !remote.isEmpty, remote != ".", merge.hasPrefix("refs/heads/") {
            return (remote, String(merge.dropFirst("refs/heads/".count)))
        }
        let remotes = runGit(args: ["remote"], cwd: repoPath).stdout
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let guess: String
        if remotes.contains("origin") {
            guess = "origin"
        } else if remotes.count == 1, let only = remotes.first {
            guess = only
        } else {
            return nil
        }
        let tracked = runGit(args: ["rev-parse", "--verify", "--quiet", "refs/remotes/\(guess)/\(branch)"], cwd: repoPath)
        return tracked.exit == 0 ? (guess, branch) : nil
    }

    /// The working tree that has `branch` checked out, if any.
    static func checkoutPath(of branch: String, repoPath: String) -> String? {
        let list = runGit(args: ["worktree", "list", "--porcelain"], cwd: repoPath).stdout
        var path: String?
        for line in list.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("worktree ") {
                path = String(line.dropFirst("worktree ".count))
            } else if line == "branch refs/heads/\(branch)", let path, FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// git's own reason: its `error:` / `fatal:` line, else the last line.
    private static func lastLine(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.first { $0.hasPrefix("error:") || $0.hasPrefix("fatal:") } ?? lines.last ?? "unknown error"
    }
}
