import XCTest
@testable import OrchestratorCore

/// Pure-function tests for the **Default-branch pin** guard (PRD_26):
/// `outstandingWorktrees(in:)` and `canChangeDefaultBranch(in:to:)`. No
/// real `git worktree` is exercised — `TerminalSession.worktreePath` is
/// just a string field, so the trees are synthesized in-memory.
@MainActor
final class OutstandingWorktreesTests: XCTestCase {
    // MARK: - outstandingWorktrees

    func testOutstandingWorktreesReturnsEmptyForChildlessProject() {
        let root = makeRoot()
        XCTAssertTrue(outstandingWorktrees(in: root).isEmpty)
    }

    func testOutstandingWorktreesReturnsOnlyWorktreeBearingSessions() {
        let root = makeRoot()
        let plain = makeSession(in: root)
        let wt = makeSession(in: root, worktreePath: "/tmp/wt-a")
        let anotherPlain = makeSession(in: root)
        root.children = [plain, wt, anotherPlain]

        let result = outstandingWorktrees(in: root)
        XCTAssertEqual(result.map(\.id), [wt.id])
    }

    func testOutstandingWorktreesWalksNestedChildren() {
        let root = makeRoot()
        let topPlain = makeSession(in: root)
        let nestedWT = makeSession(in: root, worktreePath: "/tmp/nested-wt")
        topPlain.children = [nestedWT]
        let topWT = makeSession(in: root, worktreePath: "/tmp/top-wt")
        root.children = [topPlain, topWT]

        // Preorder-DFS: nested worktree (under topPlain) precedes topWT.
        let result = outstandingWorktrees(in: root)
        XCTAssertEqual(result.map(\.id), [nestedWT.id, topWT.id])
    }

    // MARK: - canChangeDefaultBranch

    func testCanChangeIsAllowedNoopWhenNewValueEqualsCurrent() {
        let root = makeRoot(defaultBranch: "main")
        // Even with worktrees outstanding, a no-op is never refused.
        root.children = [makeSession(in: root, worktreePath: "/tmp/wt")]
        XCTAssertEqual(canChangeDefaultBranch(in: root, to: "main"), .allowedNoop)
    }

    func testCanChangeIsAllowedNoopWhenBothNilRegardlessOfWorktrees() {
        let root = makeRoot(defaultBranch: nil)
        root.children = [makeSession(in: root, worktreePath: "/tmp/wt")]
        XCTAssertEqual(canChangeDefaultBranch(in: root, to: nil), .allowedNoop)
    }

    func testCanChangeIsAllowedWhenNoWorktreesAndValueChanges() {
        let root = makeRoot(defaultBranch: "main")
        XCTAssertEqual(canChangeDefaultBranch(in: root, to: "develop"), .allowed)
    }

    func testCanChangeIsAllowedWhenSettingFromNilWithNoWorktrees() {
        let root = makeRoot(defaultBranch: nil)
        XCTAssertEqual(canChangeDefaultBranch(in: root, to: "main"), .allowed)
    }

    func testCanChangeIsRefusedWhenWorktreesExistAndValueChanges() {
        let root = makeRoot(defaultBranch: "main")
        let wt = makeSession(in: root, worktreePath: "/tmp/wt")
        root.children = [wt]

        XCTAssertEqual(
            canChangeDefaultBranch(in: root, to: "develop"),
            .refused(blocking: [wt])
        )
    }

    func testCanChangeIsRefusedWhenClearingDefaultWithWorktreesOutstanding() {
        let root = makeRoot(defaultBranch: "main")
        let wt = makeSession(in: root, worktreePath: "/tmp/wt")
        root.children = [wt]

        // Clearing the pin (nil) is treated like any other value change.
        XCTAssertEqual(
            canChangeDefaultBranch(in: root, to: nil),
            .refused(blocking: [wt])
        )
    }

    func testCanChangeRefusedListsAllWorktreesInPreorderDFS() {
        let root = makeRoot(defaultBranch: "main")
        let topPlain = makeSession(in: root)
        let nestedWT = makeSession(in: root, worktreePath: "/tmp/nested-wt")
        topPlain.children = [nestedWT]
        let topWT = makeSession(in: root, worktreePath: "/tmp/top-wt")
        root.children = [topPlain, topWT]

        guard case let .refused(blocking) = canChangeDefaultBranch(in: root, to: "develop") else {
            return XCTFail("expected .refused")
        }
        XCTAssertEqual(blocking.map(\.id), [nestedWT.id, topWT.id])
    }

    // MARK: - Helpers

    private func makeRoot(defaultBranch: String? = nil) -> RootProject {
        RootProject(cwd: "/tmp/orchestrator-test-project", defaultBranch: defaultBranch)
    }

    private func makeSession(in root: RootProject, worktreePath: String? = nil) -> TerminalSession {
        TerminalSession(
            projectID: root.id,
            projectSocketPath: "/tmp/orchestrator-test.sock",
            initialCwd: nil,
            worktreePath: worktreePath
        )
    }
}
