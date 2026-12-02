import XCTest
@testable import OrchestratorCore

/// Team-section worktree grouping, per-worktree colors, and the spawn
/// sheet's user-chosen worktree name.
@MainActor
final class WorktreeTeamGroupingTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func agent(_ title: String, worktree: String? = nil, forkedFrom: String? = nil) -> TerminalSession {
        TerminalSession(
            projectID: UUID(),
            projectSocketPath: "/tmp/x.sock",
            initialCwd: worktree ?? "/repo",
            customTitle: title,
            kind: .claude,
            worktreePath: worktree,
            worktreeBranch: worktree.map { "worktree/" + ($0 as NSString).lastPathComponent },
            worktreeForkedFrom: forkedFrom
        )
    }

    func testMembersGroupUnderTheAgentTheWorktreeWasSpawnedWith() {
        let plain = agent("design-system")
        let follower = agent("slice2", worktree: "/wt/nav-1")
        let leader = agent("navigation", worktree: "/wt/nav-1", forkedFrom: "main")
        let other = agent("rwg", worktree: "/wt/rwg-2", forkedFrom: "main")
        let sub = agent("rwg-sub", worktree: "/wt/rwg-2/packages/api")

        let entries = WorktreeTeamGrouping.entries(for: [plain, follower, leader, other, sub])

        XCTAssertEqual(entries.count, 3)
        guard case .agent(let a) = entries[0] else { return XCTFail("expected plain agent first") }
        XCTAssertTrue(a === plain)
        guard case .worktree(let nav) = entries[1] else { return XCTFail("expected nav group") }
        XCTAssertTrue(nav.leader === leader, "the forked-from agent leads even when it isn't first")
        XCTAssertEqual(nav.members.map(\.displayTitle), ["slice2"])
        guard case .worktree(let rwg) = entries[2] else { return XCTFail("expected rwg group") }
        XCTAssertEqual(rwg.path, "/wt/rwg-2")
        XCTAssertEqual(rwg.members.map(\.displayTitle), ["rwg-sub"], "an agent in a subfolder joins the worktree")
    }

    func testGroupWithoutForkBaseIsLedByFirstAgent() {
        let a = agent("a", worktree: "/wt/x")
        let b = agent("b", worktree: "/wt/x")
        guard case .worktree(let g) = WorktreeTeamGrouping.entries(for: [a, b]).first else { return XCTFail() }
        XCTAssertTrue(g.leader === a)
        XCTAssertEqual(g.members.count, 1)
    }

    func testColorsAreAssignedLeastUsedFirstAndKeptStable() {
        let root = RootProject(cwd: "/repo")
        root.children = [agent("a", worktree: "/wt/a", forkedFrom: "main"), agent("b", worktree: "/wt/b", forkedFrom: "main")]
        XCTAssertTrue(root.assignMissingWorktreeColors())
        let a = root.worktreeColor(forPath: "/wt/a")
        let b = root.worktreeColor(forPath: "/wt/b")
        XCTAssertNotEqual(a, b)
        XCTAssertFalse(root.assignMissingWorktreeColors(), "already-colored worktrees keep their color")

        root.setWorktreeColor(.mint, forPath: "/wt/a/")
        XCTAssertEqual(root.worktreeColor(forPath: "/wt/a"), .mint)

        root.children.removeLast()
        XCTAssertEqual(Array(root.liveWorktreeColors.keys), ["/wt/a"], "closed worktrees are not persisted")
    }

    func testExactNameUsesTheNameAndFallsBackToSuffixWhenTaken() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-wt-name-\(UUID().uuidString)", isDirectory: true)
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        tempDirs.append(base)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "t"],
                     ["config", "commit.gpgsign", "false"], ["commit", "-q", "--allow-empty", "-m", "seed"]] {
            XCTAssertEqual(Worktrees.runGit(args: args, cwd: repo.path).exit, 0, "git \(args)")
        }

        let first = try Worktrees.create(repoPath: repo.path, hint: "checkout redesign", base: "main", exactName: true)
        XCTAssertEqual(first.branch, "worktree/checkout-redesign")
        XCTAssertEqual((first.path as NSString).lastPathComponent, "checkout-redesign")

        let second = try Worktrees.create(repoPath: repo.path, hint: "checkout redesign", base: "main", exactName: true)
        XCTAssertTrue(second.branch.hasPrefix("worktree/checkout-redesign-"))
        XCTAssertNotEqual(second.path, first.path)
    }
}
