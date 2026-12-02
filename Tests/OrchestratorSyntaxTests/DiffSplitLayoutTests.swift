import XCTest
import OrchestratorShared
@testable import OrchestratorSyntax

final class DiffSplitLayoutTests: XCTestCase {
    /// rows: 0 hunk, 1 ctx, 2 -a, 3 -b, 4 +A, 5 ctx, 6 +new, 7 -gone
    private let diff = UnifiedDiff.parse("""
    @@ -1,5 +1,4 @@
     keep
    -a
    -b
    +A
     mid
    +new
    -gone
    """, path: "x.swift")

    func testRemovedRunsPairWithTheAddedRunAfterThem() {
        let layout = DiffLayout(diff: diff)
        XCTAssertEqual(layout.splitRows, [
            .hunk(0),
            .pair(left: 1, right: 1),
            .pair(left: 2, right: 4),
            .pair(left: 3, right: nil),
            .pair(left: 5, right: 5),
            .pair(left: nil, right: 6),
            .pair(left: 7, right: nil),
        ])
        XCTAssertEqual(layout.splitPosition[4], 2, "an added line sits beside the removal it replaces")
        XCTAssertEqual(layout.splitPosition[3], 3)
        XCTAssertEqual(layout.splitRows[2].indices, [2, 4])
        XCTAssertEqual(layout.splitRows[1].indices, [1])
    }

    func testADragOverSplitRowsCoversEveryLayoutRowBetween() {
        let layout = DiffLayout(diff: diff)
        XCTAssertEqual(layout.rows(splitFrom: 2, to: 2), 2...4)
        XCTAssertEqual(layout.rows(splitFrom: 4, to: 1), 1...5)
        XCTAssertEqual(layout.rows(splitFrom: 3, to: 3), 3...3)
        XCTAssertNil(layout.rows(splitFrom: 0, to: 99))
    }
}
