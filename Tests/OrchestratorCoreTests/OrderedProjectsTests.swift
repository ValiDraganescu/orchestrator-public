import XCTest
@testable import OrchestratorCore

/// Pure-function tests for `orderedProjects(_:sortMode:)` — the
/// store-owned projection that derives the **Projects sidebar** order
/// from `roots` + the active `ProjectSortMode` (PRD_28 / TASK_1).
///
/// This slice implements only the `.dateAdded` branch (literal `roots`
/// insertion order); `.usage` and `.manual` are placeholders that fall
/// through to insertion order until TASK_2 / TASK_3 fill them in, so
/// those branches are tested only for the placeholder behaviour.
@MainActor
final class OrderedProjectsTests: XCTestCase {
    /// Build N roots in a known insertion order. `cwd` doubles as a
    /// stable identity probe in the assertions.
    private func makeRoots(_ names: [String]) -> [RootProject] {
        names.map { RootProject(cwd: "/tmp/\($0)") }
    }

    func testDateAddedPreservesInsertionOrder() {
        let roots = makeRoots(["alpha", "beta", "gamma"])
        let ordered = orderedProjects(roots, sortMode: .dateAdded)
        XCTAssertEqual(ordered.map(\.id), roots.map(\.id))
    }

    func testDateAddedDoesNotReorderByTitle() {
        // A custom title that would sort earlier alphabetically must NOT
        // move the root — `.dateAdded` is insertion order, not title order.
        let roots = makeRoots(["z-folder", "a-folder"])
        roots[0].setCustomTitle("Zulu")
        roots[1].setCustomTitle("Alpha")
        let ordered = orderedProjects(roots, sortMode: .dateAdded)
        XCTAssertEqual(ordered.map(\.id), roots.map(\.id))
    }

}
