import XCTest
@testable import OrchestratorCore

/// The zoom path is the treemap's navigation state; these assert the three
/// rules the canvas, the breadcrumb and Escape all lean on.
final class TreemapZoomPathTests: XCTestCase {

    func testComponentsOfRootIsEmpty() {
        XCTAssertEqual(TreemapZoomPath.components(""), [])
        XCTAssertEqual(TreemapZoomPath.components("a/b/c"), ["a", "b", "c"])
    }

    func testParentDropsTheLastComponent() {
        XCTAssertEqual(TreemapZoomPath.parent("a/b/c"), "a/b")
        XCTAssertEqual(TreemapZoomPath.parent("a"), "")
    }

    /// Escape at the root must not move: the pane stays open and zoomed out.
    func testParentOfRootIsRoot() {
        XCTAssertEqual(TreemapZoomPath.parent(""), "")
    }

    func testCrumbsAreCumulativePrefixes() {
        XCTAssertEqual(TreemapZoomPath.crumbs("a/b/c"), ["a", "a/b", "a/b/c"])
        XCTAssertEqual(TreemapZoomPath.crumbs(""), [])
    }
}
