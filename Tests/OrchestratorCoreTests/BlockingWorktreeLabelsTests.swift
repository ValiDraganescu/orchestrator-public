import XCTest
@testable import OrchestratorCore

/// Tests for the **Project Settings popover**'s pin-guard refusal
/// banner labelling (PRD_26 TASK_7). `blockingWorktreeLabels(_:)`
/// formats `outstandingWorktrees(in:)` output for human display; the
/// popover renders the strings verbatim, so the format is the
/// contract the UI depends on.
@MainActor
final class BlockingWorktreeLabelsTests: XCTestCase {
    func testTwoOutstandingWorktreesRefuseAndLabelBoth() {
        let root = makeRoot(defaultBranch: "main")
        let wtA = makeSession(
            in: root,
            title: "PRD_18-kanban",
            worktreePath: "/tmp/wt-a",
            worktreeBranch: "worktree/PRD_18-kanban-a3f1b2c4"
        )
        let wtB = makeSession(
            in: root,
            title: "PRD_19-runs",
            worktreePath: "/tmp/wt-b",
            worktreeBranch: "worktree/PRD_19-runs-9c8d7e6f"
        )
        root.children = [wtA, wtB]

        // The guard refuses any change to a different value when
        // worktrees are outstanding — this is the trigger the popover
        // uses to disable the picker and show the banner.
        let result = canChangeDefaultBranch(in: root, to: "feature/x")
        guard case .refused(let blocking) = result else {
            XCTFail("expected .refused with two blocking sessions, got \(result)")
            return
        }
        XCTAssertEqual(blocking.map(\.id), [wtA.id, wtB.id])

        // The exact strings the banner renders. Format:
        // `<branch> (<displayTitle>)`.
        let labels = blockingWorktreeLabels(blocking)
        XCTAssertEqual(labels, [
            "worktree/PRD_18-kanban-a3f1b2c4 (PRD_18-kanban)",
            "worktree/PRD_19-runs-9c8d7e6f (PRD_19-runs)",
        ])
    }

    func testWorktreeWithoutBranchFallsBackToTitleOnly() {
        // Defensive: `outstandingWorktrees` filters on `worktreePath`,
        // not `worktreeBranch`, so a session could legally appear in
        // the blocking list with a nil branch. The banner must still
        // name it instead of rendering an empty bullet.
        let root = makeRoot()
        let session = makeSession(
            in: root,
            title: "headless worktree",
            worktreePath: "/tmp/no-branch",
            worktreeBranch: nil
        )
        XCTAssertEqual(blockingWorktreeLabels([session]), ["headless worktree"])
    }

    // MARK: - Helpers

    private func makeRoot(defaultBranch: String? = nil) -> RootProject {
        RootProject(cwd: "/tmp/orchestrator-test-project", defaultBranch: defaultBranch)
    }

    private func makeSession(
        in root: RootProject,
        title: String,
        worktreePath: String,
        worktreeBranch: String?
    ) -> TerminalSession {
        TerminalSession(
            projectID: root.id,
            projectSocketPath: "/tmp/orchestrator-test.sock",
            initialCwd: nil,
            customTitle: title,
            worktreePath: worktreePath,
            worktreeBranch: worktreeBranch
        )
    }
}
