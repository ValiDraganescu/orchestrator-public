import XCTest
import OrchestratorUI

final class PaneFitTests: XCTestCase {
    func testWidthsThatFitAreKept() {
        XCTAssertEqual(PaneFit.squeeze([300, 260, 440], minimums: [240, 180, 320], into: 1200), [300, 260, 440])
    }

    func testANarrowRoomTakesTheSameShareOfEachPanesSlack() {
        // 1000 into 870: 130 over; slack 60 + 80 + 120 = 260, half of each.
        XCTAssertEqual(PaneFit.squeeze([300, 260, 440], minimums: [240, 180, 320], into: 870), [270, 220, 380])
    }

    func testNoPaneGoesBelowItsMinimum() {
        XCTAssertEqual(PaneFit.squeeze([300, 260, 440], minimums: [240, 180, 320], into: 400), [240, 180, 320])
    }

    func testUnmeasuredRoomKeepsTheWidths() {
        XCTAssertEqual(PaneFit.squeeze([300, 260], minimums: [240, 180], into: 0), [300, 260])
    }

    func testColumnsDropInOrderUntilTheRestFit() {
        let widths: [CGFloat] = [100, 200, 50, 80]
        XCTAssertEqual(PaneFit.shown(widths, dropOrder: [1, 3, 0], into: 500), [0, 1, 2, 3])
        XCTAssertEqual(PaneFit.shown(widths, dropOrder: [1, 3, 0], into: 300), [0, 2, 3])
        XCTAssertEqual(PaneFit.shown(widths, dropOrder: [1, 3, 0], into: 160), [0, 2])
        // Index 2 isn't in the drop order: it stays even when nothing fits.
        XCTAssertEqual(PaneFit.shown(widths, dropOrder: [1, 3, 0], into: 10), [2])
        XCTAssertEqual(PaneFit.shown(widths, dropOrder: [1, 3, 0], into: 0), [0, 1, 2, 3])
    }
}
