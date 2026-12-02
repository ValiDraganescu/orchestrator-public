import XCTest
@testable import OrchestratorCore

/// Real-filesystem tests for `Worktrees.mergeAndCleanup` after PRD_26 /
/// TASK_3: the merge target is now sourced from the project's current
/// `defaultBranch` parameter, NOT from `session.worktreeForkedFrom`
/// (ADR-0003 — default-branch exclusivity).
///
/// Same throwaway-git-repo pattern used by `DispatchPMRunStampTests`. No
/// mocks; git is the contract here.
final class WorktreesMergeAndCleanupTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    /// AC-3: `mergeAndCleanup` with a `nil` defaultBranch must throw
    /// `WTError.defaultBranchUnset` BEFORE touching git — silent fallback
    /// is forbidden by ADR-0003.
    func testRejectsNilDefaultBranch() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")

        XCTAssertThrowsError(
            try Worktrees.mergeAndCleanup(
                repoPath: repo.path,
                worktreePath: repo.appendingPathComponent("dummy").path,
                branch: "worktree/dummy-00000000",
                defaultBranch: nil,
                deleteBranchAfter: false
            )
        ) { error in
            guard case Worktrees.WTError.defaultBranchUnset = error else {
                XCTFail("Expected .defaultBranchUnset, got \(error)")
                return
            }
        }
    }

    /// Same check for empty string — treated identically to nil. Avoids a
    /// silently-empty `git checkout ""` exposing the user to a confusing
    /// git error.
    func testRejectsEmptyDefaultBranch() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")

        XCTAssertThrowsError(
            try Worktrees.mergeAndCleanup(
                repoPath: repo.path,
                worktreePath: repo.appendingPathComponent("dummy").path,
                branch: "worktree/dummy-00000000",
                defaultBranch: "",
                deleteBranchAfter: false
            )
        ) { error in
            guard case Worktrees.WTError.defaultBranchUnset = error else {
                XCTFail("Expected .defaultBranchUnset, got \(error)")
                return
            }
        }
    }

    /// AC-4: the load-bearing case for TASK_3 — a worktree was forked
    /// from `develop` (historical `session.worktreeForkedFrom = "develop"`)
    /// but the project's current `defaultBranch` is `main`. The merge
    /// MUST land on `main`, not `develop`.
    func testMergesIntoCurrentDefaultBranchNotHistoricalForkBase() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")

        // Set up: `main` is the seeded initial branch. Create `develop` from
        // the same root commit and add a commit so it has a distinct tip we
        // can later assert moved or didn't.
        try runGit(["branch", "develop"], in: repo)
        try runGit(["checkout", "develop"], in: repo)
        let devFile = repo.appendingPathComponent("develop-only.txt")
        try "develop\n".write(to: devFile, atomically: true, encoding: .utf8)
        try runGit(["add", "develop-only.txt"], in: repo)
        try runGit(["commit", "-q", "-m", "develop-only commit"], in: repo)
        try runGit(["checkout", "main"], in: repo)

        // Snapshot the SHAs of both branches before the cleanup so we can
        // tell where the merge commit landed. The merge target's branch
        // SHA advances (parent of merge = old tip; child = merge commit);
        // the other branch's SHA stays put.
        let mainBefore = try runGit(["rev-parse", "main"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let developBefore = try runGit(["rev-parse", "develop"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Create a worktree forked from `develop` — historical fork base.
        let created = try Worktrees.create(repoPath: repo.path, hint: "test", base: "develop")

        // Commit something in the worktree so the merge has content.
        let wtFile = URL(fileURLWithPath: created.path)
            .appendingPathComponent("worktree-change.txt")
        try "wt\n".write(to: wtFile, atomically: true, encoding: .utf8)
        try runGit(["add", "worktree-change.txt"], in: URL(fileURLWithPath: created.path))
        try runGit(["commit", "-q", "-m", "worktree change"], in: URL(fileURLWithPath: created.path))

        // The call under test: defaultBranch = "main", historical fork =
        // "develop" — must merge into main.
        try Worktrees.mergeAndCleanup(
            repoPath: repo.path,
            worktreePath: created.path,
            branch: created.branch,
            defaultBranch: "main",
            deleteBranchAfter: true
        )

        // Repo HEAD must be on the merge target after cleanup.
        let head = try runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(head, "main", "Repo HEAD must be on the merge target")

        // `main` advanced (a `--no-ff` merge commit was created on top of
        // `mainBefore`). This is the load-bearing assertion: it can ONLY
        // pass if the merge ran against `main`.
        let mainAfter = try runGit(["rev-parse", "main"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotEqual(
            mainAfter, mainBefore,
            "`main` tip must advance — proves the merge commit was created on `main`"
        )
        // Confirm the merge commit's first parent IS the prior `main` tip.
        // `--no-ff` puts the target's old tip in parent slot 1, the merged
        // branch in slot 2.
        let parent1 = try runGit(["rev-parse", "main^1"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            parent1, mainBefore,
            "`main`'s new tip must be a merge commit whose first parent is the prior `main` SHA"
        )

        // `develop` was NOT advanced. If the merge had silently retargeted
        // to the historical fork base, `develop` would now have a new tip.
        let developAfter = try runGit(["rev-parse", "develop"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            developAfter, developBefore,
            "`develop` tip must be unchanged — its movement would prove the merge retargeted to the historical fork base"
        )

        // The worktree dir is gone.
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: created.path),
            "worktree directory must be removed by cleanup"
        )

        // The worktree branch is deleted locally (deleteBranchAfter: true).
        let branchList = try runGit(
            ["branch", "--list", "--format=%(refname:short)"], in: repo
        )
        XCTAssertFalse(
            branchList.contains(created.branch),
            "worktree branch must be deleted after cleanup with deleteBranchAfter:true"
        )
    }

    // MARK: - Orphaned worktree folder

    /// The folder survives but git no longer lists it: its `.git` link is
    /// gone and a prune dropped the admin entry, leaving only Finder's
    /// `.DS_Store`. `git worktree remove` refuses that path ("is not a
    /// working tree", exit 128), so cleanup must delete the folder itself.
    private func makeOrphanedWorktree(in repo: URL) throws -> (path: String, branch: String, base: String) {
        let created = try Worktrees.create(repoPath: repo.path, hint: "orphan", base: "main")
        tempDirs.append(URL(fileURLWithPath: created.path).deletingLastPathComponent())
        let dir = URL(fileURLWithPath: created.path)
        for entry in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir.appendingPathComponent(entry))
        }
        try Data().write(to: dir.appendingPathComponent(".DS_Store"))
        try runGit(["worktree", "prune"], in: repo)
        XCTAssertFalse(Worktrees.isRegisteredWorktree(repoPath: repo.path, path: created.path))
        return created
    }

    func testRemoveWithoutMergeDeletesOrphanedFolderAndBranch() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")
        let created = try makeOrphanedWorktree(in: repo)

        try Worktrees.removeWithoutMerge(repoPath: repo.path, worktreePath: created.path, branch: created.branch)

        XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
        let branches = try runGit(["branch", "--list", "--format=%(refname:short)"], in: repo)
        XCTAssertFalse(branches.contains(created.branch))
    }

    func testMergeAndCleanupDeletesOrphanedFolder() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")
        let created = try makeOrphanedWorktree(in: repo)

        try Worktrees.mergeAndCleanup(
            repoPath: repo.path,
            worktreePath: created.path,
            branch: created.branch,
            defaultBranch: "main",
            deleteBranchAfter: true
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
        let branches = try runGit(["branch", "--list", "--format=%(refname:short)"], in: repo)
        XCTAssertFalse(branches.contains(created.branch))
    }

    // MARK: - Removable paths

    func testRemovablePathsAreTheTwoWorktreeNamespaces() {
        let repo = "/Users/me/git/app"
        XCTAssertTrue(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/app-worktrees/nav"))
        XCTAssertTrue(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/app/.claude/worktrees/agent-a1e9"))
        XCTAssertTrue(Worktrees.isRemovableWorktreePath(repoPath: repo + "/", worktreePath: "/Users/me/git/app-worktrees/nav/"))
        XCTAssertFalse(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/app-worktrees"),
                       "the namespace folder itself")
        XCTAssertFalse(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/app-worktrees/../app"))
        XCTAssertFalse(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/app/src"))
        XCTAssertFalse(Worktrees.isRemovableWorktreePath(repoPath: repo, worktreePath: "/Users/me/git/other-worktrees/nav"))
    }

    /// Claude Code's own worktrees (`<repo>/.claude/worktrees/…`) can be
    /// deleted from the worktree picker too.
    func testRemoveWithoutMergeDeletesClaudeCodeWorktree() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")
        let path = repo.appendingPathComponent(".claude/worktrees/agent-1").path
        try runGit(["worktree", "add", "-q", "-b", "research/scan", path], in: repo)

        try Worktrees.removeWithoutMerge(repoPath: repo.path, worktreePath: path, branch: "research/scan")

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let branches = try runGit(["branch", "--list", "--format=%(refname:short)"], in: repo)
        XCTAssertFalse(branches.contains("research/scan"))
    }

    /// An unsafe path is refused BEFORE the merge: refusing after it
    /// would leave the branch merged and the folder still on disk.
    func testMergeAndCleanupRefusesUnsafePathBeforeMerging() throws {
        let repo = try makeTempGitRepo(initialBranch: "main")
        let path = repo.deletingLastPathComponent().appendingPathComponent("stray-\(UUID().uuidString)").path
        tempDirs.append(URL(fileURLWithPath: path))
        try runGit(["worktree", "add", "-q", "-b", "stray", path], in: repo)
        try "x\n".write(toFile: path + "/x.txt", atomically: true, encoding: .utf8)
        try runGit(["add", "x.txt"], in: URL(fileURLWithPath: path))
        try runGit(["commit", "-q", "-m", "x"], in: URL(fileURLWithPath: path))

        XCTAssertThrowsError(try Worktrees.mergeAndCleanup(
            repoPath: repo.path, worktreePath: path, branch: "stray",
            defaultBranch: "main", deleteBranchAfter: true
        )) { error in
            guard case Worktrees.WTError.unsafePath = error else {
                return XCTFail("Expected .unsafePath, got \(error)")
            }
        }
        let merged = try runGit(["branch", "--merged", "main", "--format=%(refname:short)"], in: repo)
        XCTAssertFalse(merged.contains("stray"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    // MARK: - Helpers

    /// Throwaway repo with a single commit on `initialBranch`. Returns
    /// the repo root. Auto-cleaned in `tearDown`.
    private func makeTempGitRepo(initialBranch: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-worktree-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDirs.append(base)
        try runGit(["init", "-q", "-b", initialBranch], in: base)
        try runGit(["config", "user.email", "test@orchestrator.local"], in: base)
        try runGit(["config", "user.name", "Orchestrator Tests"], in: base)
        try runGit(["config", "commit.gpgsign", "false"], in: base)
        let seed = base.appendingPathComponent("README.md")
        try "seed\n".write(to: seed, atomically: true, encoding: .utf8)
        try runGit(["add", "README.md"], in: base)
        try runGit(["commit", "-q", "-m", "seed"], in: base)
        return base
    }

    @discardableResult
    private func runGit(_ args: [String], in repo: URL) throws -> String {
        let p = Process()
        p.launchPath = "/usr/bin/env"
        p.arguments = ["git"] + args
        p.currentDirectoryURL = repo
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "WorktreesMergeAndCleanupTests.git",
                code: Int(p.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(stderr)"]
            )
        }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
