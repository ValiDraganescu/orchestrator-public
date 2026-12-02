import XCTest
@testable import OrchestratorCore

final class AppTabOrderTests: XCTestCase {
    private let all = ["projects", "audio", "servers", "notes"]

    func testEmptySavedIsDefaultOrder() {
        XCTAssertEqual(AppTabOrder.normalized(saved: [], all: all), all)
    }

    func testSavedOrderWinsAndNewTabsAppend() {
        XCTAssertEqual(AppTabOrder.normalized(saved: ["notes", "projects"], all: all),
                       ["notes", "projects", "audio", "servers"])
    }

    func testUnknownAndDuplicateIdsDropped() {
        XCTAssertEqual(AppTabOrder.normalized(saved: ["gone", "servers", "servers", "projects"], all: all),
                       ["servers", "projects", "audio", "notes"])
    }

    func testMoving() {
        XCTAssertEqual(AppTabOrder.moving("projects", to: 2, in: all), ["audio", "servers", "projects", "notes"])
        XCTAssertEqual(AppTabOrder.moving("notes", to: 0, in: all), ["notes", "projects", "audio", "servers"])
        XCTAssertEqual(AppTabOrder.moving("audio", to: 99, in: all), ["projects", "servers", "notes", "audio"])
        XCTAssertEqual(AppTabOrder.moving("audio", to: -3, in: all), ["audio", "projects", "servers", "notes"])
        XCTAssertEqual(AppTabOrder.moving("missing", to: 0, in: all), all)
    }
}
