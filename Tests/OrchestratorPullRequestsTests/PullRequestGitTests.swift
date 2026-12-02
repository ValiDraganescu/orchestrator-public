import XCTest
import OrchestratorCore
@testable import OrchestratorPullRequests

/// The git plumbing against a real repository: a bare "origin" with a
/// `refs/pull/1/head` ref (what GitHub serves), a clone as the project.
final class PullRequestGitTests: XCTestCase {
    private var root: URL!
    private var origin: String!
    private var project: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        origin = root.appendingPathComponent("origin.git").path
        project = root.appendingPathComponent("project").path

        // Seed: a work repo with main (a.txt), a PR branch with changes,
        // pushed to the bare origin as refs/heads/main + refs/pull/1/head.
        let seed = root.appendingPathComponent("seed").path
        try FileManager.default.createDirectory(atPath: seed, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], seed)
        try git(["config", "user.email", "t@example.com"], seed)
        try git(["config", "user.name", "T"], seed)
        try "one\ntwo\nthree\n".write(toFile: seed + "/a.txt", atomically: true, encoding: .utf8)
        try git(["add", "."], seed)
        try git(["commit", "-q", "-m", "base"], seed)
        try git(["checkout", "-q", "-b", "feature"], seed)
        try "one\n2\nthree\nfour\n".write(toFile: seed + "/a.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: seed + "/b.txt", atomically: true, encoding: .utf8)
        try git(["add", "."], seed)
        try git(["commit", "-q", "-m", "pr"], seed)
        try git(["init", "-q", "--bare", origin], root.path)
        try git(["push", "-q", origin, "main:refs/heads/main", "feature:refs/pull/1/head"], seed)
        try git(["clone", "-q", origin, project], root.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func git(_ args: [String], _ cwd: String) throws {
        let r = Worktrees.runGit(args: args, cwd: cwd)
        if r.exit != 0 { throw NSError(domain: "git", code: Int(r.exit), userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")): \(r.stderr)"]) }
    }

    private func sha(_ ref: String, in cwd: String) -> String {
        Worktrees.runGit(args: ["rev-parse", ref], cwd: cwd).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What GitHub does to a PR after the review started: the base moves
    /// on (a commit the project never fetched), the PR is merged with a
    /// merge commit, and later the base branch is deleted on origin.
    /// Returns GitHub's `baseRefOid` for the merged PR: the base tip just
    /// before the merge.
    private func mergeThePullRequestOnOrigin() throws -> String {
        let seed = root.appendingPathComponent("seed").path
        try git(["checkout", "-q", "main"], seed)
        try "later\n".write(toFile: seed + "/c.txt", atomically: true, encoding: .utf8)
        try git(["add", "."], seed)
        try git(["commit", "-q", "-m", "main moves on"], seed)
        let baseRefOid = sha("HEAD", in: seed)
        try git(["merge", "-q", "--no-ff", "-m", "Merge pull request #1", "feature"], seed)
        try git(["push", "-q", origin, "main:refs/heads/main"], seed)
        return baseRefOid
    }

    func testPinnedBaseKeepsTheDiffOfAMergedPullRequest() throws {
        let head = sha("refs/pull/1/head", in: origin)
        let forkPoint = sha("refs/heads/main", in: origin)
        let baseRefOid = try mergeThePullRequestOnOrigin()
        XCTAssertNotEqual(Worktrees.runGit(args: ["cat-file", "-e", baseRefOid], cwd: project).exit, 0, "the project has not seen the base move yet")

        let checkout = try PullRequestGit.checkout(repoPath: project, number: 1, headSHA: head, baseRef: "main", baseRefOid: baseRefOid)
        XCTAssertEqual(checkout.baseSHA, forkPoint, "merge-base of GitHub's baseRefOid (fetched by SHA) and the head")
        XCTAssertEqual(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD").map(\.path), ["a.txt", "b.txt"])
        XCTAssertEqual(try PullRequestGit.diff(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD", path: "a.txt").hunks.count, 1)

        // Unpinned (a pre-v3 review): origin/main now contains the head, so the live merge-base is the head and the diff is empty.
        XCTAssertEqual(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: nil, baseRef: "main", head: "HEAD"), [])

        // The base branch is deleted on origin after the merge (no such
        // ref anywhere any more): the pinned diff still works, the live
        // one has nothing to merge-base against.
        try git(["update-ref", "-d", "refs/heads/main"], origin)
        try git(["update-ref", "-d", "refs/remotes/origin/main"], project)
        XCTAssertEqual(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "gone", head: "HEAD").map(\.path), ["a.txt", "b.txt"])
        XCTAssertThrowsError(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: nil, baseRef: "gone", head: "HEAD")) { error in
            guard case PullRequestError.ghFailed(_, let output) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(output.contains("not available locally"))
        }
        // A pinned SHA nobody can serve falls back to the live merge-base rather than failing on the pin itself.
        XCTAssertThrowsError(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: "0000000000000000000000000000000000000000", baseRef: "gone", head: "HEAD"))
        XCTAssertEqual(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: "0000000000000000000000000000000000000000", baseRef: "main", head: "HEAD").map(\.path), ["a.txt", "b.txt"], "…the local `main` here is still the fork point")
    }

    /// The reviewer commits a proof test on the review branch: the review's
    /// diff stays the PR's (pinned to its head), the commit is listed, and
    /// it pushes to the PR's branch, never forced.
    func testReviewerTestCommitsStayOutOfTheDiffAndPush() throws {
        let head = sha("refs/pull/1/head", in: origin)
        try git(["push", "-q", origin, "\(head):refs/heads/feature"], root.appendingPathComponent("seed").path)
        let checkout = try PullRequestGit.checkout(repoPath: project, number: 1, headSHA: head, baseRef: "main")
        try git(["config", "user.email", "r@example.com"], checkout.path)
        try git(["config", "user.name", "Reviewer"], checkout.path)
        XCTAssertEqual(PullRequestGit.reviewerCommits(worktree: checkout.path, head: head), [])

        try FileManager.default.createDirectory(atPath: checkout.path + "/tests", withIntermediateDirectories: true)
        try "assert a == 2\n".write(toFile: checkout.path + "/tests/a_test.py", atomically: true, encoding: .utf8)
        try git(["add", "tests/a_test.py"], checkout.path)
        try git(["commit", "-q", "-m", "test: reproduce a.txt is wrong"], checkout.path)

        let commits = PullRequestGit.reviewerCommits(worktree: checkout.path, head: head)
        XCTAssertEqual(commits.map(\.subject), ["test: reproduce a.txt is wrong"])
        XCTAssertEqual(commits.first?.files, ["tests/a_test.py"])
        XCTAssertEqual(commits.first?.nonTestFiles, [])
        XCTAssertEqual(try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: head).map(\.path), ["a.txt", "b.txt"], "the review is still the PR's change")
        XCTAssertTrue(try PullRequestGit.diffAll(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: head)["tests/a_test.py"] == nil)
        XCTAssertTrue(PullRequestGit.testPatch(worktree: checkout.path, head: head).contains("tests/a_test.py"))

        try PullRequestGit.pushTests(worktree: checkout.path, remote: "origin", branch: "feature")
        XCTAssertEqual(sha("refs/heads/feature", in: origin), sha("HEAD", in: checkout.path))

        // The author pushes meanwhile: a second push is refused, not forced.
        try "more\n".write(toFile: checkout.path + "/tests/b_test.py", atomically: true, encoding: .utf8)
        try git(["add", "."], checkout.path)
        try git(["commit", "-q", "-m", "test: another"], checkout.path)
        let seed = root.appendingPathComponent("seed").path
        try git(["fetch", "-q", origin, "feature"], seed)
        try git(["checkout", "-q", "-B", "feature", "FETCH_HEAD"], seed)
        try "author\n".write(toFile: seed + "/c.txt", atomically: true, encoding: .utf8)
        try git(["add", "."], seed)
        try git(["commit", "-q", "-m", "author pushes"], seed)
        try git(["push", "-q", origin, "feature:refs/heads/feature"], seed)
        XCTAssertThrowsError(try PullRequestGit.pushTests(worktree: checkout.path, remote: "origin", branch: "feature"))
        XCTAssertEqual(sha("refs/heads/feature", in: origin), sha("HEAD", in: seed), "the author's commit is kept")
    }

    func testOriginURLFromConfig() {
        XCTAssertEqual(PullRequestGit.originURL(repoPath: project), origin)
        XCTAssertNil(PullRequestGit.originURL(repoPath: root.path))
    }

    func testCheckoutDiffChangedFilesAndDiscard() throws {
        let head = Worktrees.runGit(args: ["rev-parse", "refs/pull/1/head"], cwd: origin).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let checkout = try PullRequestGit.checkout(repoPath: project, number: 1, headSHA: head, baseRef: "main")
        XCTAssertEqual(checkout.path, root.appendingPathComponent("project-worktrees/pr-1").path)
        XCTAssertEqual(checkout.branch, "pr/1-\(head.prefix(7))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: checkout.path + "/b.txt"))
        XCTAssertEqual(Worktrees.runGit(args: ["rev-parse", "HEAD"], cwd: checkout.path).stdout.trimmingCharacters(in: .whitespacesAndNewlines), head)
        XCTAssertTrue(Worktrees.isLinkedWorktree(checkout.path))

        // The origin URL resolves from inside the linked worktree too.
        XCTAssertEqual(PullRequestGit.originURL(repoPath: checkout.path), origin)

        XCTAssertEqual(checkout.baseSHA, sha("refs/heads/main", in: origin), "without a baseRefOid the pin is the merge-base with origin/<base>")
        let files = try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD")
        XCTAssertEqual(files.map(\.path), ["a.txt", "b.txt"])
        XCTAssertEqual(files[0].additions, 2)
        XCTAssertEqual(files[0].deletions, 1)
        XCTAssertEqual(files[0].status, "modified")
        XCTAssertEqual(files[1].status, "added")

        let diff = try PullRequestGit.diff(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD", path: "a.txt")
        XCTAssertEqual(diff.hunks.count, 1)
        let kinds = diff.hunks[0].lines.map(\.kind)
        XCTAssertEqual(kinds, [.context, .removed, .added, .context, .added])
        XCTAssertEqual(diff.hunks[0].lines[2].newNumber, 2)
        XCTAssertEqual(diff.hunks[0].lines[4].newNumber, 4)
        XCTAssertEqual(diff.hunks[0].lines[4].text, "four")

        // Starting again on the same PR replaces the folder cleanly.
        let again = try PullRequestGit.checkout(repoPath: project, number: 1, headSHA: head, baseRef: "main")
        XCTAssertEqual(again.path, checkout.path)

        try PullRequestGit.discard(repoPath: project, worktreePath: again.path, branch: again.branch, number: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
        XCTAssertNotEqual(Worktrees.runGit(args: ["rev-parse", "--verify", "--quiet", "refs/pr/1"], cwd: project).exit, 0)
        XCTAssertNotEqual(Worktrees.runGit(args: ["rev-parse", "--verify", "--quiet", "refs/heads/\(again.branch)"], cwd: project).exit, 0)
    }

    /// The workspace preloads every diff in one git call: it must give
    /// exactly what opening each file one by one gives.
    func testOneCallDiffMatchesThePerFileDiffs() throws {
        let head = sha("refs/pull/1/head", in: origin)
        let checkout = try PullRequestGit.checkout(repoPath: project, number: 1, headSHA: head, baseRef: "main")
        let all = try PullRequestGit.diffAll(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD")
        let files = try PullRequestGit.changedFiles(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD")
        XCTAssertEqual(Set(all.keys), Set(files.map(\.path)))
        for file in files {
            let one = try PullRequestGit.diff(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD", path: file.path)
            XCTAssertEqual(all[file.path], one, file.path)
        }
    }

    /// The point of the preload, measured: a 60-file PR in one git call
    /// against 60 calls (what opening each file used to cost). Prints both.
    func testPreloadingAWholeReviewIsOneCheapCall() throws {
        let seed = root.appendingPathComponent("seed").path
        try git(["checkout", "-q", "-b", "big", "main"], seed)
        for i in 0..<60 {
            try (0..<40).map { "line \($0) of file \(i)" }.joined(separator: "\n").write(toFile: seed + "/f\(i).swift", atomically: true, encoding: .utf8)
        }
        try git(["add", "."], seed)
        try git(["commit", "-q", "-m", "big"], seed)
        try git(["push", "-q", origin, "big:refs/pull/2/head"], seed)
        let head = sha("refs/pull/2/head", in: origin)
        let checkout = try PullRequestGit.checkout(repoPath: project, number: 2, headSHA: head, baseRef: "main")

        var start = Date()
        let all = try PullRequestGit.diffAll(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD")
        let oneCall = Date().timeIntervalSince(start)
        XCTAssertEqual(all.count, 60)
        XCTAssertTrue(all.values.allSatisfy { $0.hunks.first?.lines.count == 40 })

        start = Date()
        for i in 0..<60 {
            _ = try PullRequestGit.diff(worktree: checkout.path, baseSHA: checkout.baseSHA, baseRef: "main", head: "HEAD", path: "f\(i).swift")
        }
        let perFile = Date().timeIntervalSince(start)
        print(String(format: "PR-PRELOAD 60 files: one call %.0f ms, one per file %.0f ms", oneCall * 1000, perFile * 1000))
        XCTAssertLessThan(oneCall, perFile / 5, "one git call for the whole review, not one per file")
        XCTAssertLessThan(oneCall, 1.0, "a 60-file review preloads well under a second")
    }

    func testCheckoutOfMissingPullRequestFails() {
        XCTAssertThrowsError(try PullRequestGit.checkout(repoPath: project, number: 42, headSHA: "deadbeef", baseRef: "main")) { error in
            guard case PullRequestError.ghFailed(let command, _) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(command.contains("refs/pull/42/head"))
        }
    }
}
