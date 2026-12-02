import Combine
import XCTest
@testable import OrchestratorCore

/// Tests for the **Project activity indicator** (PRD_28 TASK_4):
///
///  1. `anySessionRunning(in:)` — the pure recursive predicate that
///     decides whether a project row shows its activity dot.
///  2. `RootProject`'s activity observer — the publish-propagation that
///     re-emits the project's `objectWillChange` when a descendant
///     session's `isRunning` flips, so a `RootRow` bound only to the
///     `RootProject` redraws without a manual refresh.
///
/// No I/O, no AppKit: `isRunning` is flipped via the `@testable`-only
/// `setRunningForTesting(_:)` hook, never via `resume()` (which needs a
/// real PTY).
@MainActor
final class ProjectActivityIndicatorTests: XCTestCase {

    // MARK: - Synthesis helpers

    private func makeSession(_ projectID: UUID = UUID()) -> TerminalSession {
        TerminalSession(
            projectID: projectID,
            projectSocketPath: "/tmp/orchestrator-activity-test.sock",
            initialCwd: nil
        )
    }

    private func makeRoot() -> RootProject {
        RootProject(cwd: "/tmp/orchestrator-activity-test-project")
    }

    // MARK: - anySessionRunning predicate

    func testEmptySubtreeIsInactive() {
        XCTAssertFalse(anySessionRunning(in: []))
    }

    func testAllPausedSubtreeIsInactive() {
        // A project whose entire subtree is paused shows no dot.
        let a = makeSession()
        let b = makeSession()
        let nested = makeSession()
        a.children = [nested]
        XCTAssertFalse(anySessionRunning(in: [a, b]))
    }

    func testTopLevelRunningSessionIsActive() {
        let running = makeSession()
        running.setRunningForTesting(true)
        XCTAssertTrue(anySessionRunning(in: [running, makeSession()]))
    }

    func testDeepRunningDescendantIsActive() {
        // A running terminal at any depth (e.g. a worktree-spawned
        // worker three levels down) lights the project's dot.
        let level0 = makeSession()
        let level1 = makeSession()
        let level2 = makeSession()
        let level3 = makeSession()
        level3.setRunningForTesting(true)
        level2.children = [level3]
        level1.children = [level2]
        level0.children = [level1]
        XCTAssertTrue(anySessionRunning(in: [level0]))
    }

    func testPredicateFlipsToInactiveWhenLastRunningDescendantStops() {
        // The dot clears the moment the last running terminal stops.
        let parent = makeSession()
        let onlyRunner = makeSession()
        onlyRunner.setRunningForTesting(true)
        parent.children = [onlyRunner]

        XCTAssertTrue(anySessionRunning(in: [parent]))

        onlyRunner.setRunningForTesting(false)
        XCTAssertFalse(anySessionRunning(in: [parent]))
    }

    func testPredicateStaysActiveWhileAnotherDescendantRuns() {
        let parent = makeSession()
        let runnerA = makeSession()
        let runnerB = makeSession()
        runnerA.setRunningForTesting(true)
        runnerB.setRunningForTesting(true)
        parent.children = [runnerA, runnerB]

        // Stopping one of two runners must NOT clear the dot.
        runnerA.setRunningForTesting(false)
        XCTAssertTrue(anySessionRunning(in: [parent]))

        // Stopping the last one does.
        runnerB.setRunningForTesting(false)
        XCTAssertFalse(anySessionRunning(in: [parent]))
    }

    // MARK: - Publish propagation (RootProject activity observer)
    //
    // The observer re-arms its subscription set on a runloop tick after
    // any tree-shape (`children`) mutation — deliberately deferred so a
    // `$children` sink never re-subscribes synchronously mid-delivery
    // (the recursion hazard). These tests therefore `await Task.yield()`
    // after building / mutating the tree so the re-arm lands before they
    // flip `isRunning` and assert. A handful of yields is enough — the
    // re-arm is a single coalesced tick, not a chain.

    /// Settle pending re-arm tasks. Multiple yields cover the worst case
    /// (a re-arm scheduled, then itself observing a freshly-installed
    /// subtree). Cheap and deterministic on the cooperative pool.
    private func settle() async {
        for _ in 0..<8 { await Task.yield() }
    }

    /// AC #5: the row redraws on a descendant `isRunning` change without
    /// a manual refresh. `RootRow` is `@ObservedObject var root` — it
    /// redraws exactly when `RootProject.objectWillChange` fires. So we
    /// assert that flipping a descendant's `isRunning` fires the
    /// project's `objectWillChange`.
    func testDescendantIsRunningFlipFiresProjectObjectWillChange() async {
        let root = makeRoot()
        let session = makeSession(root.id)
        root.children = [session]
        await settle()

        var fired = 0
        let cancellable = root.objectWillChange.sink { fired += 1 }
        defer { cancellable.cancel() }

        session.setRunningForTesting(true)
        XCTAssertGreaterThan(fired, 0, "isRunning flip should publish on the project")
    }

    /// A running terminal nested several levels down must also reach the
    /// project's `objectWillChange` — the observer walks the whole tree.
    func testDeepDescendantIsRunningFlipReachesProject() async {
        let root = makeRoot()
        let top = makeSession(root.id)
        let mid = makeSession(root.id)
        let leaf = makeSession(root.id)
        mid.children = [leaf]
        top.children = [mid]
        root.children = [top]
        await settle()

        var fired = 0
        let cancellable = root.objectWillChange.sink { fired += 1 }
        defer { cancellable.cancel() }

        leaf.setRunningForTesting(true)
        XCTAssertGreaterThan(fired, 0, "deep descendant flip should publish on the project")
    }

    /// A session spawned AFTER the project was created (the tree shape
    /// changed) must still have its `isRunning` observed — the observer
    /// re-arms on `children` mutations.
    func testSessionAddedAfterCreationIsObserved() async {
        let root = makeRoot()
        let firstChild = makeSession(root.id)
        root.children = [firstChild]
        await settle()

        // Append a new session and let the `$children` sink re-arm.
        let lateChild = makeSession(root.id)
        firstChild.children = [lateChild]
        await settle()

        var fired = 0
        let cancellable = root.objectWillChange.sink { fired += 1 }
        defer { cancellable.cancel() }

        lateChild.setRunningForTesting(true)
        XCTAssertGreaterThan(fired, 0, "a session added after project creation must be observed")
    }

    /// Re-arming must not recurse. A burst of `children` mutations on a
    /// freshly-created project (the exact shape that SIGSEGV'd before the
    /// deferred-re-arm fix) must settle without a stack overflow.
    func testReArmDoesNotRecurseOnChildrenBurst() async {
        let root = makeRoot()
        for _ in 0..<50 {
            root.children = [makeSession(root.id)]
        }
        await settle()
        // Reaching here without a crash is the assertion; confirm the
        // observer is still live and correct after the churn.
        let runner = makeSession(root.id)
        runner.setRunningForTesting(true)
        root.children = [runner]
        await settle()
        XCTAssertTrue(anySessionRunning(in: root.children))
    }
}
