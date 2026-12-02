import XCTest
@testable import OrchestratorCore

/// A run executes in the checkout picked in the sidebar: the worktree when
/// one is picked, else the main checkout.
final class RunCheckoutTests: XCTestCase {
    private let root = "/Users/me/git/app"
    private let worktree = "/Users/me/git/app-worktrees/wt-1"

    func testMainCheckoutKeepsTheConfiguredCwd() {
        XCTAssertEqual(RunSession.resolvedCwd(nil, projectRoot: root, checkout: nil), root)
        XCTAssertEqual(RunSession.resolvedCwd("web", projectRoot: root, checkout: nil), "/Users/me/git/app/web")
        XCTAssertEqual(RunSession.resolvedCwd("/tmp/x", projectRoot: root, checkout: nil), "/tmp/x")
    }

    func testWorktreeRunsInTheWorktree() {
        XCTAssertEqual(RunSession.resolvedCwd(nil, projectRoot: root, checkout: worktree), worktree)
        XCTAssertEqual(RunSession.resolvedCwd("", projectRoot: root, checkout: worktree), worktree)
        XCTAssertEqual(RunSession.resolvedCwd("web", projectRoot: root, checkout: worktree), worktree + "/web")
    }

    func testAbsoluteCwdInsideTheProjectMapsIntoTheWorktree() {
        XCTAssertEqual(RunSession.resolvedCwd(root, projectRoot: root, checkout: worktree), worktree)
        XCTAssertEqual(RunSession.resolvedCwd(root + "/", projectRoot: root, checkout: worktree), worktree)
        XCTAssertEqual(RunSession.resolvedCwd(root + "/web/api", projectRoot: root, checkout: worktree), worktree + "/web/api")
    }

    func testAbsoluteCwdOutsideTheProjectIsUsedAsIs() {
        XCTAssertEqual(RunSession.resolvedCwd("/tmp/x", projectRoot: root, checkout: worktree), "/tmp/x")
        // A sibling whose name only starts with the root's is not inside it.
        XCTAssertEqual(RunSession.resolvedCwd("/Users/me/git/app2/web", projectRoot: root, checkout: worktree), "/Users/me/git/app2/web")
    }

    func testCommandPathsIntoTheMainCheckoutMapIntoTheWorktree() {
        XCTAssertEqual(RunSession.resolvedCommand("make -C \(root) game", projectRoot: root, checkout: worktree),
                       "make -C \(worktree) game")
        XCTAssertEqual(RunSession.resolvedCommand("cd \"\(root)/web\" && npm start", projectRoot: root, checkout: worktree),
                       "cd \"\(worktree)/web\" && npm start")
        XCTAssertEqual(RunSession.resolvedCommand("make -C \(root) game", projectRoot: root, checkout: nil),
                       "make -C \(root) game")
    }

    func testCommandPathsOutsideTheMainCheckoutAreLeftAlone() {
        XCTAssertEqual(RunSession.resolvedCommand("make -C \(worktree) mmo", projectRoot: root, checkout: worktree),
                       "make -C \(worktree) mmo")
        XCTAssertEqual(RunSession.resolvedCommand("ls /Users/me/git/app2/web", projectRoot: root, checkout: worktree),
                       "ls /Users/me/git/app2/web")
    }
}
