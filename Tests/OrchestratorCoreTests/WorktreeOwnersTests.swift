import XCTest
@testable import OrchestratorCore

/// `RootProject.worktreeOwners`: the worktree picker nests a worktree under
/// the checkout whose agent made it, after that agent has closed too.
@MainActor
final class WorktreeOwnersTests: XCTestCase {
    private var dir = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("wtowners-\(UUID().uuidString)").path
        for sub in ["repo", "wt/a", "wt/b"] {
            try FileManager.default.createDirectory(atPath: dir + "/" + sub, withIntermediateDirectories: true)
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func agent(in root: RootProject, worktree: String? = nil) -> TerminalSession {
        let s = TerminalSession(projectID: root.id, projectSocketPath: "/tmp/x.sock", parent: nil, initialCwd: worktree ?? root.cwd, kind: .claude)
        s.worktreePath = worktree
        return s
    }

    func testAnAgentInMainOwnsTheWorktreeItMade() {
        let root = RootProject(cwd: dir + "/repo", defaultBranch: nil)
        XCTAssertTrue(root.recordWorktreeOwner(worktree: dir + "/wt/a", owner: agent(in: root)))
        XCTAssertEqual(root.worktreeOwners[dir + "/wt/a"], dir + "/repo")
    }

    func testAnAgentInAWorktreeOwnsTheOnesItMade() {
        let root = RootProject(cwd: dir + "/repo", defaultBranch: nil)
        root.recordWorktreeOwner(worktree: dir + "/wt/b/", owner: agent(in: root, worktree: dir + "/wt/a"))
        XCTAssertEqual(root.worktreeOwners[dir + "/wt/b"], dir + "/wt/a")
    }

    func testTheFirstRecordWinsAndNothingOwnsItself() {
        let root = RootProject(cwd: dir + "/repo", defaultBranch: nil)
        root.recordWorktreeOwner(worktree: dir + "/wt/b", owner: agent(in: root))
        XCTAssertFalse(root.recordWorktreeOwner(worktree: dir + "/wt/b", owner: agent(in: root, worktree: dir + "/wt/a")))
        XCTAssertFalse(root.recordWorktreeOwner(worktree: dir + "/wt/a", owner: agent(in: root, worktree: dir + "/wt/a")))
        XCTAssertFalse(root.recordWorktreeOwner(worktree: dir + "/repo", owner: agent(in: root)))
        XCTAssertEqual(root.worktreeOwners, [dir + "/wt/b": dir + "/repo"])
    }

    func testOnlyWorktreesStillOnDiskAreSaved() {
        let root = RootProject(cwd: dir + "/repo", defaultBranch: nil)
        root.worktreeOwners = [dir + "/wt/a": dir + "/repo", dir + "/wt/gone": dir + "/repo"]
        XCTAssertEqual(root.liveWorktreeOwners, [dir + "/wt/a": dir + "/repo"])
        XCTAssertEqual(TerminalStore.serializeRoot(root).worktreeOwners, [dir + "/wt/a": dir + "/repo"])
    }

}
