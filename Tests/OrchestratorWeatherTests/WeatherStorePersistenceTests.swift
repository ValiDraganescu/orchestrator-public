import Foundation
import XCTest
@testable import OrchestratorWeather

/// What a relaunch must keep (feature done-when: a place added, reordered
/// or deleted is still so after a relaunch, and so is °C / °F and the
/// picked place), and a broken cache must not cost the places. Each store
/// has its own defaults suite and cache folder, and never fetches.
@MainActor
final class WeatherStorePersistenceTests: XCTestCase {
    private var suite = ""
    private var folder: URL!

    override func setUp() async throws {
        suite = "orc-weather-store-\(UUID().uuidString.prefix(8))"
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func store() -> WeatherStore {
        WeatherStore(defaults: UserDefaults(suiteName: suite)!, directory: folder, locate: { .denied }, fetches: false)
    }

    private func place(_ id: String) -> WeatherPlace {
        WeatherPlace(id: id, name: id.capitalized, detail: nil, latitude: 45, longitude: 25)
    }

    func testAddReorderDeleteUnitAndSelectionSurviveARelaunch() {
        let first = store()
        first.add(place("cluj"), forecast: nil)
        first.add(place("milan"), forecast: nil)
        first.add(place("denver"), forecast: nil)
        first.add(place("bucharest"), forecast: nil)
        first.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)   // Milan first
        first.remove(atOffsets: IndexSet(integer: 3))                // Bucharest gone
        first.selectedID = "denver"
        first.fahrenheit = true

        let relaunched = store()
        XCTAssertEqual(relaunched.places.map(\.id), ["milan", "cluj", "denver"])
        XCTAssertEqual(relaunched.selectedID, "denver")
        XCTAssertTrue(relaunched.fahrenheit)
    }

    func testDeletingThePickedPlacePicksTheFirstPage() {
        let first = store()
        first.add(place("cluj"), forecast: nil)
        first.add(place("milan"), forecast: nil)
        first.remove(atOffsets: IndexSet(integer: 1))
        XCTAssertEqual(first.selectedID, "cluj")
        XCTAssertEqual(store().selectedID, "cluj")
    }

    func testABrokenCacheKeepsThePlaces() throws {
        let first = store()
        first.add(place("cluj"), forecast: nil)
        // Half-written files (the QA pass did this to Lab's cache by hand).
        try Data(#"{"cluj": {"fetchedAt": "garb"#.utf8).write(to: folder.appendingPathComponent("weather-cache.json"))
        try Data("[1,2".utf8).write(to: folder.appendingPathComponent("weather-alerts.json"))
        let relaunched = store()
        XCTAssertEqual(relaunched.places.map(\.id), ["cluj"])
        XCTAssertEqual(relaunched.selectedID, "cluj")
        XCTAssertTrue(relaunched.forecasts.isEmpty)
        XCTAssertTrue(relaunched.alerts.isEmpty)
    }
}
