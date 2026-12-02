import CoreLocation
import Foundation
import XCTest
@testable import OrchestratorWeather

/// Coming back to the Weather tab lands on the place you picked (the
/// repo's navigation rule). QA 2026-11-17 saw the pick move to My Location
/// once; these pin every store path that touches `selectedID` while a
/// saved place is picked. Nothing is fetched (`fetches: false`, so the
/// reverse geocoder isn't asked either).
@MainActor
final class WeatherSelectionTests: XCTestCase {
    private var suite = ""
    private var folder: URL!
    private var fix: WeatherLocationFix = .unavailable

    override func setUp() async throws {
        suite = "orc-weather-selection-\(UUID().uuidString.prefix(8))"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func store() -> WeatherStore {
        WeatherStore(defaults: UserDefaults(suiteName: suite)!, directory: folder, locate: { [unowned self] in self.fix }, fetches: false)
    }

    private let bucharest = CLLocation(latitude: 44.4268, longitude: 26.1025)
    private let cluj = CLLocation(latitude: 46.7712, longitude: 23.6236)

    private func seeded() -> WeatherStore {
        let store = store()
        for id in ["cluj", "milan", "sfantu"] {
            store.add(WeatherPlace(id: id, name: id.capitalized, latitude: 45, longitude: 25), forecast: nil)
        }
        return store
    }

    func testALocationFixKeepsTheSavedPlacePicked() async {
        let store = seeded()
        store.selectedID = "sfantu"
        fix = .located(bucharest)                       // My Location appears above the pick
        await store.refreshAll()
        XCTAssertEqual(store.pages.map(\.id), [WeatherPlace.currentID, "cluj", "milan", "sfantu"])
        XCTAssertEqual(store.selectedID, "sfantu")
        fix = .located(cluj)                            // the Mac moved: My Location is replaced
        await store.refreshAll()
        XCTAssertEqual(store.currentPlace?.latitude, cluj.coordinate.latitude)
        XCTAssertEqual(store.selectedID, "sfantu")
        fix = .unavailable                              // no fix this time
        await store.refreshAll()
        XCTAssertEqual(store.selectedID, "sfantu")
        fix = .denied                                   // My Location goes away
        await store.refreshAll()
        XCTAssertNil(store.currentPlace)
        XCTAssertEqual(store.selectedID, "sfantu")
    }

    func testRefusingLocationWhileOnMyLocationPicksTheFirstSavedPlace() async {
        let store = seeded()
        fix = .located(bucharest)
        await store.refreshAll()
        store.selectedID = WeatherPlace.currentID
        fix = .denied
        await store.refreshAll()
        XCTAssertEqual(store.selectedID, "cluj")
    }

    func testThePickSurvivesARelaunchWithMyLocation() async {
        let first = seeded()
        fix = .located(bucharest)
        await first.refreshAll()
        first.selectedID = "milan"
        XCTAssertEqual(store().selectedID, "milan")
    }
}
