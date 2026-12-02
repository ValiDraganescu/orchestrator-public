import XCTest
@testable import OrchestratorCore

/// Pure-function tests for the **Manual project sort** (PRD_28 / TASK_3):
///   - `manualOrderedProjects(_:manualOrder:)` — the projection that
///     renders `roots` in the user's hand-sorted sequence, tolerating a
///     `manualOrder` out of sync with `roots`.
///   - `manualOrderInserting` / `manualOrderRemoving` — the pure
///     maintenance helpers used by `addRoot` (top-insert) and project
///     removal (filter).
///
/// No I/O, no AppKit, no mocks — same shape as `OrderedProjectsTests`.
@MainActor
final class ManualOrderedProjectsTests: XCTestCase {
    /// Build N roots in a known insertion order; `cwd` doubles as a
    /// readable identity probe.
    private func makeRoots(_ names: [String]) -> [RootProject] {
        names.map { RootProject(cwd: "/tmp/\($0)") }
    }

    // MARK: - manualOrderedProjects

    func testHonorsManualOrderSequence() {
        let roots = makeRoots(["a", "b", "c"])
        // Manual order is the reverse of insertion order.
        let manual = [roots[2].id, roots[1].id, roots[0].id]
        let ordered = manualOrderedProjects(roots, manualOrder: manual)
        XCTAssertEqual(ordered.map(\.id), manual)
    }

    func testIdsMissingFromManualOrderTailAppendInRootsOrder() {
        let roots = makeRoots(["a", "b", "c", "d"])
        // Only b and d are in the manual order; a and c were added in
        // another mode and must tail-append in `roots` insertion order
        // (a before c).
        let manual = [roots[3].id, roots[1].id]
        let ordered = manualOrderedProjects(roots, manualOrder: manual)
        XCTAssertEqual(
            ordered.map(\.id),
            [roots[3].id, roots[1].id, roots[0].id, roots[2].id]
        )
    }

    func testStaleIdsWithNoMatchingRootAreDropped() {
        let roots = makeRoots(["a", "b"])
        let removedID = UUID()
        // `removedID` is a since-closed project; it must not appear and
        // must not displace the real roots.
        let manual = [roots[1].id, removedID, roots[0].id]
        let ordered = manualOrderedProjects(roots, manualOrder: manual)
        XCTAssertEqual(ordered.map(\.id), [roots[1].id, roots[0].id])
    }

    func testEmptyManualOrderReproducesRootsInsertionOrder() {
        // First entry into Manual mode: `manualOrder` is empty (never
        // seeded), so every root tail-appends and the result is plain
        // insertion order.
        let roots = makeRoots(["a", "b", "c"])
        let ordered = manualOrderedProjects(roots, manualOrder: [])
        XCTAssertEqual(ordered.map(\.id), roots.map(\.id))
    }

    func testEmptyRootsYieldsEmptyRegardlessOfManualOrder() {
        XCTAssertTrue(
            manualOrderedProjects([], manualOrder: [UUID(), UUID()]).isEmpty
        )
    }

    func testDuplicateIdInManualOrderRendersRootOnce() {
        // A malformed `manualOrder` with a repeated id must not render
        // the same root twice.
        let roots = makeRoots(["a", "b"])
        let manual = [roots[0].id, roots[0].id, roots[1].id]
        let ordered = manualOrderedProjects(roots, manualOrder: manual)
        XCTAssertEqual(ordered.map(\.id), [roots[0].id, roots[1].id])
    }

    func testManualBranchOfOrderedProjectsHonorsManualOrder() {
        // The public `orderedProjects` entry point in `.manual` mode
        // delegates to `manualOrderedProjects` with the supplied vector.
        let roots = makeRoots(["a", "b", "c"])
        let manual = [roots[1].id, roots[2].id, roots[0].id]
        let ordered = orderedProjects(roots, sortMode: .manual, manualOrder: manual)
        XCTAssertEqual(ordered.map(\.id), manual)
    }

    // MARK: - manualOrderInserting (top-insert on add)

    func testInsertingTopInsertsNewId() {
        let a = UUID(), b = UUID(), fresh = UUID()
        XCTAssertEqual(
            manualOrderInserting(fresh, into: [a, b]),
            [fresh, a, b]
        )
    }

    func testInsertingIntoEmptyOrderYieldsSingleton() {
        let fresh = UUID()
        XCTAssertEqual(manualOrderInserting(fresh, into: []), [fresh])
    }

    func testInsertingExistingIdMovesItToFrontWithoutDuplicating() {
        let a = UUID(), b = UUID(), c = UUID()
        // `b` already present — must move to front, not duplicate.
        XCTAssertEqual(
            manualOrderInserting(b, into: [a, b, c]),
            [b, a, c]
        )
    }

    // MARK: - manualOrderRemoving (filter on remove)

    func testRemovingFiltersIdOut() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(
            manualOrderRemoving(b, from: [a, b, c]),
            [a, c]
        )
    }

    func testRemovingAbsentIdIsNoOp() {
        let a = UUID(), b = UUID()
        let absent = UUID()
        XCTAssertEqual(
            manualOrderRemoving(absent, from: [a, b]),
            [a, b]
        )
    }

    func testRemovingFromEmptyOrderYieldsEmpty() {
        XCTAssertTrue(manualOrderRemoving(UUID(), from: []).isEmpty)
    }

    /// The defining round-trip: hand-sort, then remove a project the
    /// user dragged into the middle. The surviving order is preserved.
    func testRemoveThenRenderPreservesSurvivingHandSortedOrder() {
        let roots = makeRoots(["a", "b", "c", "d"])
        // User hand-sorted to d, c, b, a.
        var manual = roots.reversed().map(\.id)
        // Project `c` is closed.
        manual = manualOrderRemoving(roots[2].id, from: manual)
        let survivingRoots = [roots[0], roots[1], roots[3]]
        let ordered = manualOrderedProjects(survivingRoots, manualOrder: manual)
        XCTAssertEqual(
            ordered.map(\.id),
            [roots[3].id, roots[1].id, roots[0].id]
        )
    }
}
