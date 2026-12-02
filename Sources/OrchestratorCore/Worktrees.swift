import Foundation

/// Git worktree creation, listing, merge, and cleanup.
///
/// A "worktree" is a sibling-folder checkout of the project's git repo on a
/// dedicated branch — Orchestrator spawns Claude Code terminals inside one so
/// the model and any workers it dispatches can edit/commit without touching
/// the user's main working tree. Layout:
///
///   <projectParent>/<projectFolderName>-worktrees/<branchSlug>/
///
/// Cleanup merges `--no-ff` back into a target branch (default: the project's
/// default branch), removes the worktree, and optionally deletes the local
/// branch.
///
/// Every operation runs `git` synchronously via `Process` and returns
/// structured errors so the UI can present them in a sheet rather than
/// silently failing.
public enum Worktrees {

    // MARK: - Errors

    public enum WTError: LocalizedError {
        case notAGitRepo(String)
        case gitMissing
        case gitFailed(command: String, exit: Int32, stderr: String)
        case worktreeAlreadyExists(String)
        case branchInUse(String)
        case dirtyWorkingTree(String)
        case mergeConflict(String)
        case unsafePath(String)
        case defaultBranchUnset

        public var errorDescription: String? {
            switch self {
            case .notAGitRepo(let p):
                return "Not a git repository: \(p)"
            case .gitMissing:
                return "git not found on $PATH"
            case .gitFailed(let cmd, let code, let err):
                let trimmed = err.trimmingCharacters(in: .whitespacesAndNewlines)
                return "git \(cmd) failed (exit \(code))\(trimmed.isEmpty ? "" : ": \(trimmed)")"
            case .worktreeAlreadyExists(let p):
                return "A worktree already exists at \(p)"
            case .branchInUse(let b):
                return "Branch \(b) is already checked out in another worktree"
            case .dirtyWorkingTree(let path):
                return "Working tree at \(path) has uncommitted changes — commit or stash before cleanup"
            case .mergeConflict(let detail):
                return "Merge conflict — resolve manually in the worktree:\n\(detail)"
            case .unsafePath(let p):
                return "Refusing to remove path that doesn't look like a worktree: \(p)"
            case .defaultBranchUnset:
                return "Project default branch is unset — set one in Project Settings before cleaning up worktrees"
            }
        }
    }

    // MARK: - Public API

    /// Create a worktree for `repoPath` on a freshly-generated branch, forked
    /// from `base`.
    ///
    /// - Parameters:
    ///   - repoPath: absolute path to the project root (must be a git repo).
    ///   - hint: optional kebab-case label (e.g. derived from a PRD title) used
    ///           in the auto-generated branch name. Nil → uses "wt".
    ///   - base: branch to fork from. Pass the user's choice from the spawn
    ///           dialog. Validated up-front (must be a valid local ref) so
    ///           failures surface before anything is created on disk.
    ///   - exactName: use the slug as-is (`worktree/<slug>`, folder `<slug>`)
    ///           instead of appending the 8-char suffix — the spawn sheet's
    ///           user-chosen name. Falls back to the suffixed form when that
    ///           branch or folder already exists.
    /// - Returns: the created worktree's absolute path, branch name, and the
    ///   base branch it was forked from (echoed back so the caller can persist
    ///   it on the session for the cleanup-merge target).
    /// A created worktree: its path, branch, and the base it forked from.
    public typealias Created = (path: String, branch: String, base: String)

    @discardableResult
    public static func create(repoPath: String, hint: String? = nil, base: String, exactName: Bool = false) throws -> Created {
        try ensureGitRepo(at: repoPath)

        // Validate the requested base resolves to a real ref BEFORE we
        // create directories or attempt `git worktree add`. Better to fail
        // fast with a clear error than to leave half-state on disk.
        let verify = runGit(args: ["rev-parse", "--verify", "--quiet", base], cwd: repoPath)
        if verify.exit != 0 {
            throw WTError.gitFailed(command: "rev-parse \(base)", exit: verify.exit, stderr: "branch '\(base)' does not exist locally")
        }

        let parent = (repoPath as NSString).deletingLastPathComponent
        let projectName = (repoPath as NSString).lastPathComponent
        let worktreesDir = (parent as NSString).appendingPathComponent("\(projectName)-worktrees")
        try ensureDir(worktreesDir)

        let baseSlug = sanitizeSlug(hint) ?? "wt"
        let short = String(UUID().uuidString.prefix(8)).lowercased()
        // `worktree/<slug>-<short>` keeps every Orchestrator-managed branch
        // under a single namespace so users can see them at a glance in
        // `git branch`. The 8-char suffix prevents collisions when a hint
        // is reused.
        var branch = "worktree/\(baseSlug)-\(short)"
        var leaf = "\(baseSlug)-\(short)"
        if exactName, let exact = sanitizeSlug(hint) {
            let exactPath = (worktreesDir as NSString).appendingPathComponent(exact)
            let taken = runGit(args: ["rev-parse", "--verify", "--quiet", "refs/heads/worktree/\(exact)"], cwd: repoPath).exit == 0
            if !taken && !FileManager.default.fileExists(atPath: exactPath) {
                branch = "worktree/\(exact)"
                leaf = exact
            }
        }
        let path = (worktreesDir as NSString).appendingPathComponent(leaf)

        if FileManager.default.fileExists(atPath: path) {
            throw WTError.worktreeAlreadyExists(path)
        }

        let result = runGit(
            args: ["worktree", "add", "-b", branch, path, base],
            cwd: repoPath
        )
        if result.exit != 0 {
            let stderr = result.stderr
            if stderr.contains("already used by worktree") || stderr.contains("is already checked out") {
                throw WTError.branchInUse(branch)
            }
            throw WTError.gitFailed(command: "worktree add", exit: result.exit, stderr: stderr)
        }
        return (path: path, branch: branch, base: base)
    }

    /// Merge `branch` (which lives in the worktree at `worktreePath`) back into
    /// the project's current `defaultBranch` of `repoPath` and remove the
    /// worktree.
    ///
    /// `defaultBranch` is sourced from `RootProject.defaultBranch` at merge
    /// time — NOT from `session.worktreeForkedFrom`. Per ADR-0003
    /// (Default-branch exclusivity), the merge target is whatever the
    /// project's default branch is now; the historical fork base is kept
    /// on the session purely as diagnostic info. A `nil` value is rejected
    /// up-front with `WTError.defaultBranchUnset` rather than falling back
    /// silently — TASK_7 pins the default while worktrees exist so this
    /// case shouldn't arise in practice.
    ///
    /// Steps, in order — any failure stops the chain and surfaces an error:
    ///   1. require `defaultBranch` to be non-nil
    ///   2. require a clean working tree inside the worktree
    ///   3. `git fetch` (best-effort; non-fatal)
    ///   4. checkout the default branch in the main repo, fast-forward via
    ///      pull (best-effort; non-fatal so offline cleanups still work)
    ///   5. `git merge --no-ff <branch>` — refuses on conflict
    ///   6. `git worktree remove <worktreePath>`
    ///   7. optionally `git branch -d <branch>` (local)
    ///   8. optionally `git push origin --delete <branch>` (remote) —
    ///      only attempted when `deleteRemoteBranchAfter` is true. The
    ///      caller is responsible for confirming the remote actually has
    ///      the branch (see `hasRemoteBranch`); we still surface a clear
    ///      error if the push fails.
    ///
    /// Throws on any of the failure modes above. UI is responsible for
    /// presenting the LocalizedError.
    public static func mergeAndCleanup(
        repoPath: String,
        worktreePath: String,
        branch: String,
        defaultBranch: String?,
        deleteBranchAfter: Bool,
        deleteRemoteBranchAfter: Bool = false,
        remote: String = "origin"
    ) throws {
        // 1. Default branch must be set — refuse silent fallback.
        guard let targetBranch = defaultBranch, !targetBranch.isEmpty else {
            throw WTError.defaultBranchUnset
        }
        try ensureGitRepo(at: repoPath)
        // Vet the path before merging: refusing after the merge would
        // leave the branch merged and the worktree still on disk.
        guard isRemovableWorktreePath(repoPath: repoPath, worktreePath: worktreePath) else {
            throw WTError.unsafePath(worktreePath)
        }

        // 2. Clean working tree inside the worktree (uncommitted changes
        //    would be silently lost on `worktree remove`).
        //    An orphaned folder (git already pruned the worktree) has nothing
        //    tracked to lose, and `git status` inside it would fail.
        if isRegisteredWorktree(repoPath: repoPath, path: worktreePath) {
            let dirty = runGit(args: ["status", "--porcelain"], cwd: worktreePath)
            if dirty.exit != 0 {
                throw WTError.gitFailed(command: "status", exit: dirty.exit, stderr: dirty.stderr)
            }
            if !dirty.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw WTError.dirtyWorkingTree(worktreePath)
            }
        }

        // 3. Fetch (best-effort).
        _ = runGit(args: ["fetch", "--quiet"], cwd: repoPath)

        // 4. Checkout target in the main repo and try to pull. Failures are
        //    non-fatal — offline merges still need to work.
        let checkout = runGit(args: ["checkout", targetBranch], cwd: repoPath)
        if checkout.exit != 0 {
            throw WTError.gitFailed(command: "checkout \(targetBranch)", exit: checkout.exit, stderr: checkout.stderr)
        }
        _ = runGit(args: ["pull", "--ff-only", "--quiet"], cwd: repoPath)

        // 5. Merge --no-ff.
        let merge = runGit(args: ["merge", "--no-ff", "--no-edit", branch], cwd: repoPath)
        if merge.exit != 0 {
            // Abort the half-applied merge before surfacing — leaving the
            // user's main working tree in a CONFLICT state is much worse than
            // forcing them to re-attempt cleanup after manual resolution.
            _ = runGit(args: ["merge", "--abort"], cwd: repoPath)
            let detail = merge.stderr.isEmpty ? merge.stdout : merge.stderr
            throw WTError.mergeConflict(detail)
        }

        // 6. Remove the worktree (path vetted by `isRemovableWorktreePath`
        //    before anything ran).
        if isRegisteredWorktree(repoPath: repoPath, path: worktreePath) {
            let remove = runGit(args: ["worktree", "remove", worktreePath], cwd: repoPath)
            if remove.exit != 0 {
                // `--force` covers the case where the worktree dir contains
                // build artefacts the user generated that aren't tracked.
                let forced = runGit(args: ["worktree", "remove", "--force", worktreePath], cwd: repoPath)
                if forced.exit != 0 {
                    throw WTError.gitFailed(command: "worktree remove", exit: forced.exit, stderr: forced.stderr)
                }
            }
        } else {
            try removeOrphanedWorktreeFolder(worktreePath)
        }

        // 7. Delete local branch (optional).
        if deleteBranchAfter {
            _ = runGit(args: ["branch", "-d", branch], cwd: repoPath)
        }

        // 8. Delete remote branch (optional). Only attempt when the user
        //    explicitly opted in — we never push without consent. Errors
        //    here surface to the user but the rest of the cleanup has
        //    already succeeded, so this is the last step.
        if deleteRemoteBranchAfter {
            let push = runGit(args: ["push", remote, "--delete", branch], cwd: repoPath)
            if push.exit != 0 {
                throw WTError.gitFailed(
                    command: "push \(remote) --delete \(branch)",
                    exit: push.exit,
                    stderr: push.stderr
                )
            }
        }
    }

    /// Does the remote `remote` currently have a branch named `branch`?
    /// Implemented via `git ls-remote --exit-code --heads` so we don't
    /// rely on stale local refs (refs/remotes/...) — those can lag behind
    /// the actual remote until the next fetch.
    ///
    /// Returns false on any non-success exit (branch missing, network
    /// failure, no remote configured, …) so the UI can hide the
    /// "Also delete remote branch" toggle when it would be a no-op or a
    /// guaranteed failure.
    public static func hasRemoteBranch(repoPath: String, branch: String, remote: String = "origin") -> Bool {
        // First check the remote even exists locally — `ls-remote` against a
        // nonexistent remote produces a confusing fatal error.
        let remotes = runGit(args: ["remote"], cwd: repoPath)
        let names = remotes.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard names.contains(remote) else { return false }

        let r = runGit(
            args: ["ls-remote", "--exit-code", "--heads", remote, branch],
            cwd: repoPath
        )
        return r.exit == 0
    }

    /// Best-effort fast read of the project's default branch — used as the
    /// suggested merge target in the cleanup sheet.
    public static func defaultBranch(repoPath: String) -> String {
        // Prefer `origin/HEAD` if available.
        let symref = runGit(
            args: ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
            cwd: repoPath
        )
        if symref.exit == 0 {
            let v = symref.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if let slash = v.firstIndex(of: "/") {
                return String(v[v.index(after: slash)...])
            }
        }
        // Fallback: prefer `main`, then `master`, then current branch.
        for candidate in ["main", "master"] {
            let r = runGit(args: ["rev-parse", "--verify", "--quiet", candidate], cwd: repoPath)
            if r.exit == 0 { return candidate }
        }
        let head = runGit(args: ["rev-parse", "--abbrev-ref", "HEAD"], cwd: repoPath)
        return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "main"
            : head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when `path` is inside a checked-out git repository. Used by the UI
    /// to disable the "New Worktree…" menu entry on non-git roots.
    public static func isGitRepo(_ path: String) -> Bool {
        let r = runGit(args: ["rev-parse", "--is-inside-work-tree"], cwd: path)
        return r.exit == 0 && r.stdout.contains("true")
    }

    /// True when `path` is a **linked** git worktree (created by
    /// `git worktree add`) rather than the repo's main checkout.
    ///
    /// A linked worktree's per-worktree git dir (`--git-dir`, e.g.
    /// `.../.git/worktrees/<name>`) differs from the shared common dir
    /// (`--git-common-dir`, the repo's `.git`); in the main checkout the
    /// two resolve to the same path. We canonicalize both before comparing
    /// so a relative `.git` answer doesn't read as "different". Any git
    /// failure (or a non-repo path) is treated as "not a worktree".
    ///
    /// Used by `new_agent_terminal` to stamp worktree fields on a session
    /// whose `cwd` lands inside a worktree the caller created out-of-band
    /// (e.g. the Foreman's `create_worktree` + `new_agent_terminal` pair) —
    /// the manual spawn path stamps these at creation; this recovers them
    /// for the MCP path. Spawns `git`; caller MUST run off the main actor.
    /// Absolute root of the working tree containing `path` (`git rev-parse
    /// --show-toplevel`), or nil outside a repo. Spawns git — never call
    /// from a view body.
    public static func topLevel(_ path: String) -> String? {
        let r = runGit(args: ["rev-parse", "--show-toplevel"], cwd: path)
        guard r.exit == 0 else { return nil }
        let out = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? nil : out
    }

    public static func isLinkedWorktree(_ path: String) -> Bool {
        let gitDir = runGit(args: ["rev-parse", "--absolute-git-dir"], cwd: path)
        let commonDir = runGit(args: ["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd: path)
        guard gitDir.exit == 0, commonDir.exit == 0 else { return false }
        let g = URL(fileURLWithPath: gitDir.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).standardizedFileURL.path
        let c = URL(fileURLWithPath: commonDir.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).standardizedFileURL.path
        guard !g.isEmpty, !c.isEmpty else { return false }
        return g != c
    }

    /// All local branch names (no remote-tracking refs), short form. Used to
    /// populate the spawn dialog's branch picker. Excludes the project's own
    /// `worktree/<slug>-<short>` branches — those are throwaway and should
    /// never be fork bases.
    ///
    /// We deliberately do NOT filter out branches that are checked out in
    /// other worktrees: git's `worktree add -b NEW BASE` is happy to fork
    /// from a branch that's checked out elsewhere — it only refuses to
    /// re-check-out the same branch, which we never do (every spawn creates
    /// a fresh `worktree/<slug>-<short>`).
    ///
    /// Also runs `git worktree prune` first to drop stale admin entries
    /// from previous failed cleanups so the project tree stays tidy.
    ///
    /// Returns branches sorted alphabetically with a stable, predictable
    /// order. Falls back to `[]` on any git failure (the caller will show
    /// an error).
    public static func localBranches(repoPath: String) -> [String] {
        _ = runGit(args: ["worktree", "prune"], cwd: repoPath)

        let r = runGit(
            args: ["branch", "--list", "--format=%(refname:short)"],
            cwd: repoPath
        )
        guard r.exit == 0 else { return [] }
        let names = r.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return names
            .filter { !$0.hasPrefix("worktree/") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Current branch in the main working tree (`HEAD`'s short ref).
    /// Returns nil on detached HEAD or any git failure.
    public static func currentBranch(repoPath: String) -> String? {
        let r = runGit(args: ["rev-parse", "--abbrev-ref", "HEAD"], cwd: repoPath)
        guard r.exit == 0 else { return nil }
        let out = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        // Detached HEAD reports as "HEAD" — not a branch name we can fork
        // from in the cleanup-merge sense, so surface as nil.
        return (out.isEmpty || out == "HEAD") ? nil : out
    }

    /// True when `git status --porcelain` against `repoPath` reports any
    /// uncommitted changes (modified, staged, or untracked). Used by the
    /// branch-bar's switch popover (PRD_26 TASK_5) to refuse a checkout
    /// rather than risk silent loss. Treats any git failure as "dirty" —
    /// we'd rather refuse a switch than guess wrong.
    ///
    /// Spawns `git`; caller MUST run off the main actor.
    public static func isWorkingTreeDirty(repoPath: String) -> Bool {
        let r = runGit(args: ["status", "--porcelain"], cwd: repoPath)
        if r.exit != 0 { return true }
        return !dirtyEntries(porcelain: r.stdout).isEmpty
    }

    /// `git status --porcelain` lines that count as dirt. Untracked files
    /// under `.claude/` are ignored: `ProjectInitializer.mirrorLocalClaudeFiles`
    /// copies the parent checkout's agents / skills into every worktree so
    /// its agents can boot, and in a repo that does not gitignore
    /// `.claude/` they would otherwise make every worktree look dirty.
    static func dirtyEntries(porcelain: String) -> [String] {
        porcelain.split(separator: "\n").map(String.init).filter { line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            guard line.hasPrefix("?? ") else { return true }
            let path = String(line.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return !(path == ".claude/" || path.hasPrefix(".claude/"))
        }
    }

    /// Checkout `branch` in `repoPath`'s main working tree.
    ///
    /// Plain `git checkout <branch>` — no `-f`, no auto-stash, no
    /// `--detach`. The branch-bar popover (PRD_26 TASK_5) requires the
    /// working tree to be clean before the call; passing a dirty tree
    /// here will surface git's own refusal in `stderr`.
    ///
    /// Returns the raw `GitResult` so the caller can react to specific
    /// failure modes (exit code, stderr) and surface them inline in the
    /// popover. Successful checkouts return `exit == 0`.
    ///
    /// Spawns `git`; caller MUST run off the main actor.
    public static func checkout(repoPath: String, branch: String) -> GitResult {
        return runGit(args: ["checkout", branch], cwd: repoPath)
    }

    /// Remove a worktree without merging its branch. Destructive — the
    /// branch is force-deleted, so any commits unique to it are orphaned
    /// (still recoverable via `git reflog` for ~30 days, but not visible
    /// in the branch list).
    ///
    /// Caller is responsible for confirming with the user before calling
    /// this. We DO NOT pre-check for a clean working tree — the whole
    /// point of "delete without merging" is "I don't care about this
    /// work, throw it away."
    ///
    /// Steps:
    ///   1. If the worktree path no longer exists on disk, run
    ///      `git worktree prune` to clear stale admin entries (otherwise
    ///      `branch -D` complains the branch is "checked out").
    ///   2. `git worktree remove --force <path>` — force because we don't
    ///      care about uncommitted changes here. Treated as best-effort:
    ///      if the worktree is already gone we still want to try the
    ///      branch deletion below.
    ///   3. `git branch -D <branch>` — capital D for force-delete. Throws
    ///      on failure so the user sees a stale branch instead of
    ///      believing the cleanup succeeded. "Branch not found" is the
    ///      one tolerated outcome (already cleaned up out-of-band).
    public static func removeWithoutMerge(
        repoPath: String,
        worktreePath: String,
        branch: String
    ) throws {
        try ensureGitRepo(at: repoPath)

        // Sanity-check the path. Same guard as mergeAndCleanup — never let
        // a malformed worktreePath turn into a recursive rm-rf of something
        // outside the namespace.
        guard isRemovableWorktreePath(repoPath: repoPath, worktreePath: worktreePath) else {
            throw WTError.unsafePath(worktreePath)
        }

        // 1. Prune first — if the worktree directory was deleted out of
        //    band (or by a previous failed cleanup), git still believes
        //    the branch is "checked out" and refuses `branch -D`. Prune
        //    is a no-op when nothing is stale, so it's always safe to run.
        _ = runGit(args: ["worktree", "prune"], cwd: repoPath)

        // 2. Best-effort worktree remove. If it fails because the path is
        //    already gone, that's fine — keep going to the branch step.
        //    If it fails for any other reason, surface that error.
        //    A folder git no longer lists (pruned above, or its `.git` link
        //    is gone — Finder leaves a `.DS_Store` behind) is not a working
        //    tree to git, and `worktree remove` refuses it with exit 128.
        if isRegisteredWorktree(repoPath: repoPath, path: worktreePath) {
            let remove = runGit(args: ["worktree", "remove", "--force", worktreePath], cwd: repoPath)
            if remove.exit != 0 {
                throw WTError.gitFailed(command: "worktree remove --force", exit: remove.exit, stderr: remove.stderr)
            }
        } else {
            try removeOrphanedWorktreeFolder(worktreePath)
        }

        // 3. Force-delete the branch. If the branch no longer exists at
        //    all (already cleaned up out-of-band), git's stderr says
        //    "not found" / "branch ... not found" — treat that as success.
        //    Anything else throws so the user knows cleanup didn't fully
        //    finish (e.g. branch is checked out somewhere else).
        let del = runGit(args: ["branch", "-D", branch], cwd: repoPath)
        if del.exit != 0 {
            let stderr = del.stderr.lowercased()
            let alreadyGone = stderr.contains("not found")
                || stderr.contains("does not exist")
            if !alreadyGone {
                throw WTError.gitFailed(command: "branch -D \(branch)", exit: del.exit, stderr: del.stderr)
            }
        }
    }

    /// Is `worktreePath` inside a folder that only ever holds worktrees,
    /// so removing it can't take anything else with it? Two namespaces:
    /// `<parent>/<project>-worktrees/` (ours) and
    /// `<project>/.claude/worktrees/` (Claude Code's `--worktree` and
    /// isolated subagents). The folder itself never qualifies.
    public static func isRemovableWorktreePath(repoPath: String, worktreePath: String) -> Bool {
        let repo = WorktreeTeamGrouping.normalize(repoPath)
        let path = WorktreeTeamGrouping.normalize(worktreePath)
        let projectName = (repo as NSString).lastPathComponent
        let namespaces = [
            ((repo as NSString).deletingLastPathComponent as NSString)
                .appendingPathComponent("\(projectName)-worktrees"),
            (repo as NSString).appendingPathComponent(".claude/worktrees"),
        ]
        return namespaces.contains { ns in
            path.hasPrefix(ns + "/") && !path.dropFirst(ns.count + 1).contains("..")
        }
    }

    /// Does `git worktree list` still name `path`? Compared after
    /// resolving symlinks (`/tmp` vs `/private/tmp`, trailing slashes).
    static func isRegisteredWorktree(repoPath: String, path: String) -> Bool {
        let list = runGit(args: ["worktree", "list", "--porcelain"], cwd: repoPath)
        guard list.exit == 0 else { return false }
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return list.stdout.split(separator: "\n").contains { line in
            guard line.hasPrefix("worktree ") else { return false }
            let listed = String(line.dropFirst("worktree ".count))
            return URL(fileURLWithPath: listed).resolvingSymlinksInPath().standardizedFileURL.path == target
        }
    }

    /// Delete a worktree folder git has already forgotten. Callers have
    /// checked the path sits under `<project>-worktrees/`.
    private static func removeOrphanedWorktreeFolder(_ path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            throw WTError.gitFailed(command: "remove orphaned worktree folder", exit: 1,
                                    stderr: error.localizedDescription)
        }
    }

    // MARK: - Node.js package-manager detection

    /// Node.js package manager detected for a project root. Order of precedence:
    ///   1. `packageManager` field in `package.json` (Corepack convention).
    ///   2. Lockfile presence — pnpm > yarn > bun > npm.
    /// Returns `nil` when no `package.json` exists or no PM hint can be found.
    public enum NodePackageManager: String {
        case pnpm
        case yarn
        case bun
        case npm

        /// The exact shell command that installs dependencies for this PM.
        /// We use the non-frozen install variants intentionally: a brand-new
        /// worktree may have an older lockfile that the PM wants to update,
        /// and `--frozen-lockfile` would fail in that case. Users who want
        /// strict installs can opt in by editing the worktree spawn script.
        public var installCommand: String {
            switch self {
            case .pnpm: return "pnpm install"
            case .yarn: return "yarn install"
            case .bun:  return "bun install"
            case .npm:  return "npm install"
            }
        }

        /// `<pm> run <script>` — the form that works for every PM and reads
        /// most naturally in a run-config command field. pnpm/yarn also
        /// accept the shorter `<pm> <script>`, but `run` is universal and
        /// disambiguates from PM subcommands that collide with user scripts
        /// (e.g. a script named `install`).
        public func runCommand(forScript script: String) -> String {
            "\(rawValue) run \(script)"
        }
    }

    /// Detect the project's Node.js package manager. Returns nil when the
    /// project doesn't look like Node (no `package.json`) or no usable hint
    /// is present. Order:
    ///   1. `packageManager` field in `package.json` — wins over lockfiles.
    ///   2. Lockfile precedence — pnpm > yarn > bun > npm.
    public static func detectNodePackageManager(repoPath: String) -> NodePackageManager? {
        let fm = FileManager.default
        let pkgJSON = (repoPath as NSString).appendingPathComponent("package.json")
        guard fm.fileExists(atPath: pkgJSON) else { return nil }

        if let pmField = readPackageManagerField(pkgJSON: pkgJSON) {
            // Field looks like `pnpm@9.5.0`, `yarn@4.0.2`, `bun@1.1.0`,
            // or `npm@10.0.0`. We only care about the prefix.
            let prefix = pmField.split(separator: "@", maxSplits: 1).first.map(String.init) ?? pmField
            switch prefix.lowercased() {
            case "pnpm": return .pnpm
            case "yarn": return .yarn
            case "bun":  return .bun
            case "npm":  return .npm
            default: break
            }
        }

        // Lockfile fallback — first match wins per the precedence above.
        if fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent("pnpm-lock.yaml")) {
            return .pnpm
        }
        if fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent("yarn.lock")) {
            return .yarn
        }
        if fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent("bun.lockb"))
            || fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent("bun.lock")) {
            return .bun
        }
        if fm.fileExists(atPath: (repoPath as NSString).appendingPathComponent("package-lock.json")) {
            return .npm
        }
        // `package.json` with no lockfile and no `packageManager` field —
        // we can't reliably guess. Skip auto-install rather than picking
        // the wrong tool.
        return nil
    }

    /// Read the `packageManager` field from `package.json`. Returns nil on any
    /// parse failure — we treat the field as a hint, not a contract.
    private static func readPackageManagerField(pkgJSON: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: pkgJSON)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pm = obj["packageManager"] as? String,
              !pm.isEmpty else {
            return nil
        }
        return pm
    }

    // MARK: - Internals

    private static func ensureGitRepo(at path: String) throws {
        if !isGitRepo(path) {
            throw WTError.notAGitRepo(path)
        }
    }

    private static func resolveBaseRef(repoPath: String) -> String {
        let symref = runGit(
            args: ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
            cwd: repoPath
        )
        if symref.exit == 0 {
            let v = symref.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { return v }
        }
        for candidate in ["main", "master"] {
            let r = runGit(args: ["rev-parse", "--verify", "--quiet", candidate], cwd: repoPath)
            if r.exit == 0 { return candidate }
        }
        return "HEAD"
    }

    /// Case-preserving slug normalization: alphanumeric runs survive
    /// verbatim, anything else collapses to a single `-`. Trims leading
    /// / trailing dashes and caps at 32 chars. Empty input → nil.
    ///
    /// Case preservation is load-bearing for PRD_18's
    /// `Dispatch worktree slug` — branches like
    /// `worktree/PRD_16-kanban-run-pm-<short>` must keep the `PRD_` /
    /// `TASK_` prefix CapCase so `git branch` is legible without
    /// cross-referencing kanban state. Lowercasing here used to fold
    /// `PRD_16-...` into `prd-16-...`, which the dispatcher tests
    /// rejected. (Underscores still collapse to `-` — they're not
    /// safe-everywhere in branch names and the legibility loss is
    /// minor.)
    private static func sanitizeSlug(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var out = ""
        var lastDash = false
        for ch in raw {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastDash = false
            } else if !lastDash, !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        if out.hasSuffix("-") { out.removeLast() }
        if out.count > 32 { out = String(out.prefix(32)) }
        return out.isEmpty ? nil : out
    }

    private static func ensureDir(_ path: String) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return }
        try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    /// Resolve a `git` binary on $PATH. Cached for the life of the process —
    /// the user's PATH doesn't change while the app runs.
    ///
    /// We deliberately do NOT use a Swift `static let` lazy here. That
    /// machinery is a `dispatch_once` under the hood, and resolving git via
    /// `Process` from inside the once initializer can deadlock if the path
    /// is touched (transitively) from a SwiftUI `body` evaluation — the
    /// view graph re-enters during `Process.run()`, and any second call to
    /// the lazy hits the still-locked once token. Plain lock + nullable
    /// cache sidesteps the trap.
    private static let gitURLLock = NSLock()
    nonisolated(unsafe) private static var gitURLResolved: Bool = false
    nonisolated(unsafe) private static var gitURLCached: URL?

    /// The `git` binary `runGit` uses, for a caller that starts git itself (through
    /// `LoggedProcess`, to get a timeout). Nil when there is none.
    public static func gitExecutable() -> URL? { resolveGitURL() }

    private static func resolveGitURL() -> URL? {
        gitURLLock.lock()
        defer { gitURLLock.unlock() }
        if gitURLResolved { return gitURLCached }

        // Probe well-known paths first — covers the common Mac install
        // locations (Xcode CLT, Homebrew Intel + Apple Silicon, MacPorts,
        // Nix). Each probe is a cheap stat() call, no subprocess spawn.
        let candidates = [
            "/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/opt/local/bin/git",
            "/run/current-system/sw/bin/git",
        ]
        let fm = FileManager.default
        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                gitURLCached = URL(fileURLWithPath: path)
                gitURLResolved = true
                return gitURLCached
            }
        }
        // Fallback: ask the user's shell. Done OUTSIDE the SwiftUI body
        // evaluation path because `resolveGitURL()` is now only called
        // from `runGit`, which is itself only called from explicit user
        // actions (menu clicks, sheet buttons), never from `View.body`.
        gitURLCached = whichGit()
        gitURLResolved = true
        return gitURLCached
    }

    private static func whichGit() -> URL? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["which", "git"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let path = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return path.isEmpty ? nil : URL(fileURLWithPath: path)
        } catch {
            return nil
        }
    }

    public struct GitResult {
        public let exit: Int32
        public let stdout: String
        public let stderr: String
    }

    public static func runGit(args: [String], cwd: String) -> GitResult {
        guard let git = resolveGitURL() else {
            return GitResult(exit: 127, stdout: "", stderr: "git not found on $PATH")
        }
        let proc = Process()
        proc.executableURL = git
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        // Force English error messages so our string-matching for
        // "already checked out" stays stable across the user's locale.
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        proc.environment = env

        do {
            try proc.run()
        } catch {
            return GitResult(exit: -1, stdout: "", stderr: "spawn failed: \(error.localizedDescription)")
        }
        // Drain BOTH pipes before waiting for exit. A pipe holds 64 KB; a
        // child that writes more (`git ls-files` on a project with a couple
        // of thousand paths is ~120 KB) blocks on write(2) until someone
        // reads, and `waitUntilExit` first would wait for that forever —
        // the treemap's "Scanning…" that never ended (2026-09-15). stderr is
        // drained on a helper thread so a chatty stderr can't deadlock the
        // same way while we sit on stdout.
        let errBox = PipeDrain(errPipe.fileHandleForReading)
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        let err = errBox.wait()
        proc.waitUntilExit()
        return GitResult(
            exit: proc.terminationStatus,
            stdout: String(data: out, encoding: .utf8) ?? "",
            stderr: String(data: err, encoding: .utf8) ?? ""
        )
    }

    /// Reads one pipe to EOF on a background queue so two pipes of the same
    /// child can be drained at once. `wait()` returns the bytes.
    private final class PipeDrain: @unchecked Sendable {
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle) {
            DispatchQueue.global(qos: .userInitiated).async {
                self.data = handle.readDataToEndOfFile()
                self.done.signal()
            }
        }

        func wait() -> Data {
            done.wait()
            return data
        }
    }
}
