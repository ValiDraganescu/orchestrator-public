import XCTest
@testable import OrchestratorCore

/// Child agents (spawned by another agent) report to that agent, so they
/// never raise user notifications (`AgentNotifier`).
@MainActor
final class ChildAgentTests: XCTestCase {
    private let project = UUID()

    private func make(_ kind: SessionKind, parent: TerminalSession? = nil) -> TerminalSession {
        TerminalSession(projectID: project, projectSocketPath: "/tmp/x.sock", parent: parent, initialCwd: "/tmp", kind: kind)
    }

    func testTopLevelAgentIsNotAChild() {
        XCTAssertFalse(make(.claude).isChildAgent)
    }

    func testAgentUnderAnAgentIsAChild() {
        let main = make(.claude)
        let child = make(.claude, parent: main)
        XCTAssertTrue(child.isChildAgent)
        // `parent` is weak: keep every ancestor alive.
        let shell = make(.shell, parent: main)
        XCTAssertTrue(make(.claude, parent: shell).isChildAgent)
    }

    func testAgentUnderAShellIsNotAChild() {
        let shell = make(.shell)
        XCTAssertFalse(make(.claude, parent: shell).isChildAgent)
    }

    func testShellUnderAnAgentIsNotAnAgent() {
        let main = make(.claude)
        XCTAssertFalse(make(.shell, parent: main).isChildAgent)
    }

    /// The worktree picker nests a worktree under the checkout of the agent
    /// that spawned its agents: the nearest agent above, past shells.
    func testOwnerAgentIsTheNearestAgentAbove() {
        let main = make(.claude)
        let shell = make(.shell, parent: main)
        let child = make(.claude, parent: shell)
        let grandchild = make(.claude, parent: child)
        XCTAssertTrue(child.ownerAgent === main)
        XCTAssertTrue(grandchild.ownerAgent === child)
        XCTAssertNil(main.ownerAgent)
        XCTAssertNil(make(.claude, parent: make(.shell)).ownerAgent)
        XCTAssertNil(make(.shell, parent: main).ownerAgent)
        _ = shell
    }
}
