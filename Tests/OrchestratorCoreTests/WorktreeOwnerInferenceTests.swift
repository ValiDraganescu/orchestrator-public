import XCTest
@testable import OrchestratorCore

/// `WorktreeOwnerInference`: worktrees an agent made with git (or Claude
/// Code's isolated subagents) nest under the checkout they came from.
final class WorktreeOwnerInferenceTests: XCTestCase {
    private let repo = "/dev/app"
    private func wt(_ path: String, _ branch: String?) -> LinkedWorktree { LinkedWorktree(path: path, branch: branch) }

    private func owners(
        _ linked: [LinkedWorktree], known: Set<String> = [],
        origins: [String: WorktreeOwnerInference.Origin], heads: [String: String] = [:]
    ) -> [String: String] {
        WorktreeOwnerInference.owners(
            repoPath: repo, mainBranch: "main", linked: linked, known: known,
            origin: { origins[$0.path] ?? .init(source: nil, createdAt: nil) },
            head: { heads[$0] }
        )
    }

    func testAWorktreeMadeFromAnotherCheckoutsBranchNestsUnderIt() {
        let linked = [wt("/dev/app", "main"), wt("/dev/app-email", "feat/email"), wt("/dev/app-email-t1", "wt/email-t1"),
                      wt("/dev/app/.claude/worktrees/agent-a1", "task/email-t2")]
        let got = owners(linked, origins: [
            "/dev/app-email": .init(source: "origin/main", createdAt: "a"),
            "/dev/app-email-t1": .init(source: "feat/email", createdAt: "b"),
            "/dev/app/.claude/worktrees/agent-a1": .init(source: "refs/heads/feat/email", createdAt: "b"),
        ])
        XCTAssertEqual(got, [
            "/dev/app-email": "/dev/app",
            "/dev/app-email-t1": "/dev/app-email",
            "/dev/app/.claude/worktrees/agent-a1": "/dev/app-email",
        ])
    }

    func testOnesInOurWorktreesFolderAndRecordedOnesAreLeftAlone() {
        let linked = [wt("/dev/app-worktrees/manual", "feat/x"), wt("/dev/app-other", "feat/y")]
        let got = owners(linked, known: ["/dev/app-other"], origins: [
            "/dev/app-worktrees/manual": .init(source: "main", createdAt: "a"),
            "/dev/app-other": .init(source: "main", createdAt: "a"),
        ])
        XCTAssertEqual(got, [:])
    }

    func testMadeFromHeadMatchesTheCheckoutAtThatCommitElseMain() {
        let linked = [wt("/dev/app-a", "feat/a"), wt("/dev/app-b", "feat/b"), wt("/dev/app-c", nil)]
        let got = owners(linked, origins: [
            "/dev/app-b": .init(source: "HEAD", createdAt: "sha-a"),
        ], heads: ["/dev/app-a": "sha-a"])
        XCTAssertEqual(got["/dev/app-b"], "/dev/app-a")
        XCTAssertEqual(got["/dev/app-a"], "/dev/app")
        XCTAssertEqual(got["/dev/app-c"], "/dev/app")
    }

    func testParsesTheOldestReflogEntry() {
        let log = "c3\tcommit: more\nb2\tBranch: renamed refs/heads/x to refs/heads/y\na1\tbranch: Created from feat/data-region\n"
        XCTAssertEqual(WorktreeOwnerInference.parseCreation(log), .init(source: "feat/data-region", createdAt: "a1"))
        XCTAssertEqual(WorktreeOwnerInference.parseCreation(""), .init(source: nil, createdAt: nil))
    }

    @MainActor
    func testARecordMadeMeanwhileWins() {
        let root = RootProject(cwd: repo, defaultBranch: nil)
        root.worktreeOwners = ["/dev/app-a": "/dev/app-b"]
        root.adoptInferredWorktreeOwners(["/dev/app-a": "/dev/app", "/dev/app-c": "/dev/app"])
        XCTAssertEqual(root.worktreeOwners, ["/dev/app-a": "/dev/app-b", "/dev/app-c": "/dev/app"])
    }

    func testReadsRealGit() throws {
        let base = WorktreeTeamGrouping.normalize(URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path)
            + "/wtinfer-\(UUID().uuidString.prefix(8))"
        let repo = base + "/app"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        func git(_ args: String..., in cwd: String? = nil) {
            let r = Worktrees.runGit(args: ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, cwd: cwd ?? repo)
            XCTAssertEqual(r.exit, 0, "git \(args): \(r.stderr)")
        }
        git("init", "-q", "-b", "main")
        git("commit", "-q", "--allow-empty", "-m", "init")
        git("worktree", "add", "-q", "-b", "feat/email", base + "/app-email", "main")
        git("worktree", "add", "-q", "-b", "wt/t1", base + "/app-t1", "feat/email")
        git("worktree", "add", "-q", "-b", "worktree/manual", base + "/app-worktrees/manual", "main")
        let linked = Worktrees.linkedWorktrees(repoPath: repo)
        let got = WorktreeOwnerInference.owners(repoPath: repo, mainBranch: "main", linked: linked, known: [])
        let norm = { WorktreeTeamGrouping.normalize($0) }
        XCTAssertEqual(got, [norm(base + "/app-email"): norm(repo), norm(base + "/app-t1"): norm(base + "/app-email")])
    }
}
