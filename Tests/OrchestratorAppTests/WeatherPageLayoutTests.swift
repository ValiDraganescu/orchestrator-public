import CoreGraphics
import XCTest
@testable import Orchestrator

/// The Weather page's layout rules (decision D4): what a resize or a text
/// size change must keep.
final class WeatherPageLayoutTests: XCTestCase {
    func testTwoColumnsFrom760PointsCountedInTextSizes() {
        XCTAssertFalse(WeatherPageColumns.twoColumns(width: 759, textScale: 1))
        XCTAssertTrue(WeatherPageColumns.twoColumns(width: 760, textScale: 1))
        // A 900 pt window leaves about 630 pt of pane: one column.
        XCTAssertFalse(WeatherPageColumns.twoColumns(width: 630, textScale: 1))
        // Bigger Text needs a wider pane for the same columns.
        XCTAssertFalse(WeatherPageColumns.twoColumns(width: 900, textScale: 1.2))
        XCTAssertTrue(WeatherPageColumns.twoColumns(width: 912, textScale: 1.2))
        // Smaller Text never turns a narrow pane into two cramped columns.
        XCTAssertFalse(WeatherPageColumns.twoColumns(width: 700, textScale: 0.8))
    }

    /// QA 2026-11-17: in a full-screen 2560 pt window every square tile was
    /// about 540 pt tall and empty. The cards stop at the 1440 pt window's size.
    func testTheCardsStopGrowingOnAWidePane() {
        XCTAssertEqual(WeatherPageColumns.maxWidth(textScale: 1), 1140)
        XCTAssertEqual(WeatherPageColumns.maxWidth(textScale: 1.2), 1368, accuracy: 0.01)
        XCTAssertEqual(WeatherPageColumns.maxWidth(textScale: 0.8), 1140, "smaller text never narrows the page")
        XCTAssertTrue(WeatherPageColumns.twoColumns(width: WeatherPageColumns.maxWidth(textScale: 1.4), textScale: 1.4),
                      "the capped width still has two columns at every text size")
    }

    func testThePaintingCoversThePaneWithTheVillageInItsUpperHalf() {
        for size in [CGSize(width: 1170, height: 900), CGSize(width: 630, height: 900),
                     CGSize(width: 400, height: 1200), CGSize(width: 2000, height: 600)] {
            let frame = WeatherPaneScene.paintingFrame(in: size)
            XCTAssertEqual(frame.width * 2, frame.height, accuracy: 0.5, "\(size): the painting keeps its 1:2 shape")
            XCTAssertLessThanOrEqual(frame.minX, 0, "\(size)")
            XCTAssertLessThanOrEqual(frame.minY, 0, "\(size): no gap at the top")
            XCTAssertGreaterThanOrEqual(frame.maxX, size.width, "\(size)")
            XCTAssertGreaterThanOrEqual(frame.maxY, size.height, "\(size): no gap at the bottom")
            // The village is about 55 % down the painting.
            let village = frame.minY + frame.height * 0.55
            XCTAssertLessThanOrEqual(village, size.height * 0.55, "\(size): the village sits high, above the cards")
        }
    }
}
