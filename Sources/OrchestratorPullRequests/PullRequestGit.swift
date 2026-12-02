import Foundation
import OrchestratorCore
import OrchestratorShared

// Git plumbing of a review, on top of `Worktrees.runGit`. Every function
// here spawns git and is called off the main actor by `PullRequestStore`.
//
// Layout: the PR head is fetched into the main checkout as `refs/pr/<n>`,
// the worktree lives at `<parent>/<project>-worktrees/pr-<n>` (the same
// namespace `Worktrees.create` uses, so `Worktrees.removeWithoutMerge`
// accepts it) on a branch `pr/<n>-<short sha>` so the branch bar and
// `git branch` say what it is. The diff base is pinned at checkout:
// the merge-base of the PR's `baseRefOid` (what GitHub diffs against) and
// the head, fetched together with the head, so a base branch that moves
// on, merges the PR or gets deleted never changes or empties the diff.

enum PullRequestGit {
    /// `origin`'s URL, read from the repository's config file — no
    /// subprocess, so `PullRequestStore.remote(for:)` can be called from a
    /// SwiftUI body. Handles a linked worktree (`.git` file → gitdir →
    /// commondir) and a `url` under `[remote "origin"]`.
    static func originURL(repoPath: String) -> String? {
        guard let config = configPath(repoPath: repoPath),
              let text = try? String(contentsOfFile: config, encoding: .utf8) else { return nil }
        var inOrigin = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.lowercased().replacingOccurrences(of: " ", with: "")
                inOrigin = header == "[remote\"origin\"]"
                continue
            }
            guard inOrigin, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "url" {
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func configPath(repoPath: String) -> String? {
        let fm = FileManager.default
        let dotGit = (repoPath as NSString).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dotGit, isDirectory: &isDir) else { return nil }
        var gitDir = dotGit
        if !isDir.boolValue {
            // `gitdir: /path/to/main/.git/worktrees/<name>`
            guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
            var p = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            if !p.hasPrefix("/") { p = (repoPath as NSString).appendingPathComponent(p) }
            gitDir = (p as NSString).standardizingPath
        }
        let commondir = (gitDir as NSString).appendingPathComponent("commondir")
        if let text = try? String(contentsOfFile: commondir, encoding: .utf8) {
            var p = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.hasPrefix("/") { p = (gitDir as NSString).appendingPathComponent(p) }
            gitDir = (p as NSString).standardizingPath
        }
        let config = (gitDir as NSString).appendingPathComponent("config")
        return fm.fileExists(atPath: config) ? config : nil
    }

    static func worktreesDirectory(repoPath: String) -> String {
        let parent = (repoPath as NSString).deletingLastPathComponent
        let projectName = (repoPath as NSString).lastPathComponent
        return (parent as NSString).appendingPathComponent("\(projectName)-worktrees")
    }

    static func worktreePath(repoPath: String, number: Int) -> String {
        (worktreesDirectory(repoPath: repoPath) as NSString).appendingPathComponent("pr-\(number)")
    }

    static func branchName(number: Int, headSHA: String) -> String {
        "pr/\(number)-\(headSHA.prefix(7))"
    }

    struct Checkout {
        let path: String
        let branch: String
        /// The pinned diff base (see `pinBase`); nil when neither the
        /// PR's `baseRefOid` nor `origin/<base>` could be resolved.
        let baseSHA: String?
    }

    /// Fetch the PR head, pin the diff base, add the worktree. Throws
    /// `PullRequestError.ghFailed`-style errors with git's stderr.
    /// `baseRefOid` is the PR's base commit as GitHub reports it
    /// (`gh pr view --json baseRefOid`); nil falls back to `origin/<base>`.
    static func checkout(repoPath: String, number: Int, headSHA: String, baseRef: String, baseRefOid: String? = nil) throws -> Checkout {
        let fetch = Worktrees.runGit(args: ["fetch", "--no-tags", "origin", "+refs/pull/\(number)/head:refs/pr/\(number)"], cwd: repoPath)
        guard fetch.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git fetch origin refs/pull/\(number)/head", output: oneLine(fetch.stderr))
        }
        let baseSHA = pinBase(repoPath: repoPath, head: "refs/pr/\(number)", baseRef: baseRef, baseRefOid: baseRefOid)

        let dir = worktreesDirectory(repoPath: repoPath)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = worktreePath(repoPath: repoPath, number: number)
        let branch = branchName(number: number, headSHA: headSHA)

        // A folder left behind by an earlier review of this PR: git may or
        // may not still list it. `removeWithoutMerge` prunes, removes the
        // registered worktree or the orphaned folder, and deletes the old
        // branch (tolerating a missing one). Only ever inside the
        // `<project>-worktrees/` namespace.
        if FileManager.default.fileExists(atPath: path) {
            try Worktrees.removeWithoutMerge(repoPath: repoPath, worktreePath: path, branch: branch)
        }
        _ = Worktrees.runGit(args: ["worktree", "prune"], cwd: repoPath)

        let add = Worktrees.runGit(args: ["worktree", "add", "-B", branch, path, "refs/pr/\(number)"], cwd: repoPath)
        guard add.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git worktree add \(path)", output: oneLine(add.stderr))
        }
        return Checkout(path: path, branch: branch, baseSHA: baseSHA)
    }

    /// The commit the PR's changes are diffed against, resolved once at
    /// checkout and stored on the review: the merge-base of GitHub's
    /// `baseRefOid` (fetched by SHA — GitHub serves any reachable commit)
    /// and the head. Without a `baseRefOid`, the merge-base of
    /// `origin/<base>` and the head. Best effort: nil when neither
    /// resolves (offline and nothing local), in which case diffs fall back
    /// to the live `mergeBase`.
    static func pinBase(repoPath: String, head: String, baseRef: String, baseRefOid: String?) -> String? {
        // The base branch, best effort: the fallback below, and the
        // `origin/<base>` the brief mentions as where the PR merges.
        _ = Worktrees.runGit(args: ["fetch", "--no-tags", "origin", "+refs/heads/\(baseRef):refs/remotes/origin/\(baseRef)"], cwd: repoPath)
        if let oid = baseRefOid?.trimmingCharacters(in: .whitespacesAndNewlines), !oid.isEmpty {
            if Worktrees.runGit(args: ["cat-file", "-e", "\(oid)^{commit}"], cwd: repoPath).exit != 0 {
                _ = Worktrees.runGit(args: ["fetch", "--no-tags", "origin", oid], cwd: repoPath)
            }
            let r = Worktrees.runGit(args: ["merge-base", oid, head], cwd: repoPath)
            let sha = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.exit == 0, !sha.isEmpty { return sha }
        }
        for ref in ["refs/remotes/origin/\(baseRef)", baseRef] {
            let r = Worktrees.runGit(args: ["merge-base", ref, head], cwd: repoPath)
            let sha = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.exit == 0, !sha.isEmpty { return sha }
        }
        return nil
    }

    /// Remove the worktree + branch and the fetched ref. Best effort on the
    /// ref; the worktree step throws like `Worktrees.removeWithoutMerge`.
    static func discard(repoPath: String, worktreePath: String?, branch: String?, number: Int) throws {
        if let worktreePath {
            try Worktrees.removeWithoutMerge(repoPath: repoPath, worktreePath: worktreePath, branch: branch ?? branchName(number: number, headSHA: ""))
        }
        _ = Worktrees.runGit(args: ["update-ref", "-d", "refs/pr/\(number)"], cwd: repoPath)
    }

    /// Make sure `sha` is in the repo's object store, fetching it by SHA
    /// from origin when it is missing.
    static func ensureCommit(repoPath: String, sha: String) throws {
        if Worktrees.runGit(args: ["cat-file", "-e", "\(sha)^{commit}"], cwd: repoPath).exit == 0 { return }
        let r = Worktrees.runGit(args: ["fetch", "--no-tags", "origin", sha], cwd: repoPath)
        guard r.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git fetch origin \(sha.prefix(7))", output: oneLine(r.stderr))
        }
    }

    /// The commit to diff HEAD against: the pinned `baseSHA` when the
    /// review has one and the object is present (fetched by SHA if not),
    /// else the live merge-base of the base branch and HEAD.
    static func diffBase(worktree: String, baseSHA: String?, baseRef: String) throws -> String {
        if let sha = baseSHA?.trimmingCharacters(in: .whitespacesAndNewlines), !sha.isEmpty {
            if Worktrees.runGit(args: ["cat-file", "-e", "\(sha)^{commit}"], cwd: worktree).exit == 0 { return sha }
            _ = Worktrees.runGit(args: ["fetch", "--no-tags", "origin", sha], cwd: worktree)
            if Worktrees.runGit(args: ["cat-file", "-e", "\(sha)^{commit}"], cwd: worktree).exit == 0 { return sha }
        }
        return try mergeBase(worktree: worktree, baseRef: baseRef)
    }

    /// The live base for a review without a pinned `baseSHA` (rows from
    /// before schema v3): merge-base of the base branch and HEAD, trying
    /// `origin/<base>` then a local `<base>`.
    static func mergeBase(worktree: String, baseRef: String) throws -> String {
        for ref in ["refs/remotes/origin/\(baseRef)", baseRef] {
            let r = Worktrees.runGit(args: ["merge-base", ref, "HEAD"], cwd: worktree)
            if r.exit == 0 {
                let sha = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sha.isEmpty { return sha }
            }
        }
        throw PullRequestError.ghFailed(command: "git merge-base origin/\(baseRef) HEAD", output: "base branch '\(baseRef)' is not available locally — fetch origin and retry")
    }

    /// `head` is the PR head the review is of (`ReviewRecord.headSHA`), not
    /// the worktree's HEAD: the reviewer commits its reproduction tests on
    /// top, and those are not the PR's change. `context`: lines around each
    /// change (`FileDiff.wholeFileContext` for the whole file).
    static func diff(worktree: String, baseSHA: String?, baseRef: String, head: String, path: String, context: Int = 3) throws -> FileDiff {
        let base = try diffBase(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef)
        let r = Worktrees.runGit(args: ["diff", "--no-color", "--no-ext-diff", "-U\(context)", base, head, "--", path], cwd: worktree)
        guard r.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git diff \(base.prefix(7))..\(head.prefix(7)) -- \(path)", output: oneLine(r.stderr))
        }
        return UnifiedDiff.parse(r.stdout, path: path)
    }

    /// Every changed file's diff in one `git diff` (the workspace preloads
    /// them all instead of spawning git per file on first open).
    static func diffAll(worktree: String, baseSHA: String?, baseRef: String, head: String) throws -> [String: FileDiff] {
        let base = try diffBase(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef)
        let r = Worktrees.runGit(args: ["-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--no-renames", "-U3", base, head], cwd: worktree)
        guard r.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git diff \(base.prefix(7))..\(head.prefix(7))", output: oneLine(r.stderr))
        }
        return UnifiedDiff.parseAll(r.stdout)
    }

    static func changedFiles(worktree: String, baseSHA: String?, baseRef: String, head: String) throws -> [PullRequestFile] {
        let base = try diffBase(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef)
        let stat = Worktrees.runGit(args: ["diff", "--numstat", "--no-renames", base, head], cwd: worktree)
        guard stat.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git diff --numstat", output: oneLine(stat.stderr))
        }
        let status = Worktrees.runGit(args: ["diff", "--name-status", "--no-renames", base, head], cwd: worktree)
        var statusByPath: [String: String] = [:]
        for line in status.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0].prefix(1) {
            case "A": statusByPath[parts[1]] = "added"
            case "D": statusByPath[parts[1]] = "removed"
            case "R": statusByPath[parts[1]] = "renamed"
            default: statusByPath[parts[1]] = "modified"
            }
        }
        var out: [PullRequestFile] = []
        for line in stat.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { continue }
            // Binary files show "-\t-\tpath".
            out.append(PullRequestFile(path: parts[2], additions: Int(parts[0]) ?? 0, deletions: Int(parts[1]) ?? 0, status: statusByPath[parts[2]] ?? "modified"))
        }
        return out
    }

    // MARK: Reproduction tests

    /// The reviewer's commits on top of the PR head (`head..HEAD`), oldest
    /// first, with the files each touches. Empty when HEAD is the head, or
    /// when HEAD does not descend from it (nothing safe to push).
    static func reviewerCommits(worktree: String, head: String) -> [ReviewerCommit] {
        guard Worktrees.runGit(args: ["merge-base", "--is-ancestor", head, "HEAD"], cwd: worktree).exit == 0 else { return [] }
        let r = Worktrees.runGit(args: ["-c", "core.quotePath=false", "log", "--reverse", "--no-renames", "--format=%x1e%H%x09%s%n%b%x1d", "--name-only", "\(head)..HEAD"], cwd: worktree)
        guard r.exit == 0 else { return [] }
        return ReviewerCommit.parseLog(r.stdout)
    }

    /// `git push <remote> HEAD:refs/heads/<branch>`, never forced: GitHub
    /// refuses it when the branch moved since (the author pushed).
    static func pushTests(worktree: String, remote: String, branch: String) throws {
        let r = Worktrees.runGit(args: ["push", remote, "HEAD:refs/heads/\(branch)"], cwd: worktree)
        guard r.exit == 0 else {
            throw PullRequestError.ghFailed(command: "git push \(branch)", output: oneLine(r.stderr))
        }
    }

    /// The reviewer's commits as one patch, for a review whose tests could
    /// not be pushed: the author applies it with `git am`.
    static func testPatch(worktree: String, head: String) -> String {
        Worktrees.runGit(args: ["format-patch", "--stdout", "\(head)..HEAD"], cwd: worktree).stdout
    }

    static func oneLine(_ s: String) -> String {
        s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
