import CoreLocation
import AppKit
import OrchestratorUI
import OrchestratorWeather
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at the Weather tab: the real sidebar and pane in the
/// shared split view's shape, with the real dock over the pane, in a window
/// that is never on screen, over a `WeatherStore` read from fixture files
/// (`WeatherTabFixture`). Nothing is fetched (the store's `fetches` is off,
/// the map's radar host refuses at once); MapKit draws its own base map.
///
/// Opt-in. Writes `mac-<screen>-<width>-<theme>[-bigger].png`:
///
///     ORC_WEATHER_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter WeatherTabRenderCheck
@MainActor
final class WeatherTabRenderCheck: XCTestCase {
    private static let looks: [(suffix: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
    /// ⇧⌘+ twice.
    private static let bigger: CGFloat = 1.2
    private static let height: CGFloat = 900

    func testRendersTheWeatherTab() async throws {
        guard let out = ProcessInfo.processInfo.environment["ORC_WEATHER_SHOTS_OUT"] else {
            throw XCTSkip("set ORC_WEATHER_SHOTS_OUT")
        }
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-weather-render-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // MARK: The page

        let (store, _) = try WeatherTabFixture.store(seeded: true, scratch: scratch)
        let ui = WeatherTabUIState()
        let scale = TextScaleBox()
        stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale), size: NSSize(width: 1440, height: Self.height))
        await stage.wait("the fixture's pages load") { store.pages.count == 7 && store.forecasts.count == 7 }
        XCTAssertEqual(store.selectedID, WeatherPlace.currentID)
        XCTAssertFalse(store.locationDenied)
        for width: CGFloat in [1440, 900] {
            stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale), size: NSSize(width: width, height: Self.height))
            for look in Self.looks {
                scale.value = 1
                await shot(stage, "mac-page-\(Int(width))-\(look.suffix)", appearance: look.appearance)
            }
            scale.value = Self.bigger
            await shot(stage, "mac-page-\(Int(width))-light-bigger", appearance: .aqua)
            scale.value = 1
        }

        // Denver in °F, scrolled to nothing: the long name in the sidebar, the US AQI.
        stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale), size: NSSize(width: 1440, height: Self.height))
        store.fahrenheit = true
        ui.pick("denver", in: store)
        await shot(stage, "mac-page-denver-1440-light", appearance: .aqua)
        store.fahrenheit = false

        // MARK: The map in the pane

        ui.pick(WeatherPlace.currentID, in: store)
        ui.showingMap = true
        await stage.pause(2)   // MapKit's base map
        await shot(stage, "mac-map-1440-light", appearance: .aqua)
        // Another place while the map is up: the map follows it.
        ui.pick("vienna", in: store)
        await stage.pause(1.5)
        await shot(stage, "mac-map-vienna-1440-light", appearance: .aqua)
        ui.showingMap = false
        ui.pick(WeatherPlace.currentID, in: store)

        // MARK: The day details sheet

        ui.detail = WeatherDetailRequest(day: 0, metric: .conditions)
        await stage.wait("the day details sheet opens") { stage.window.attachedSheet != nil }
        await stage.pause(1)
        await shot(stage, "mac-details-1440-light", appearance: .aqua)
        ui.detail = nil
        await stage.wait("the sheet closes") { stage.window.attachedSheet == nil }

        // MARK: Search and preview

        ui.query = "Sal"
        ui.results = [WeatherTabFixture.place(WeatherTabFixture.salzburg),
                      WeatherPlace(id: "salonta", name: "Salonta", detail: "Bihor, Romania", latitude: 46.8, longitude: 21.65),
                      WeatherPlace(id: "salamanca", name: "Salamanca", detail: "Castile and León, Spain", latitude: 40.96, longitude: -5.66)]
        ui.preview = WeatherPreview(place: WeatherTabFixture.place(WeatherTabFixture.salzburg),
                                    forecast: try WeatherTabFixture.decodedForecast(WeatherTabFixture.salzburg))
        await shot(stage, "mac-search-1440-light", appearance: .aqua)
        stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale), size: NSSize(width: 900, height: Self.height))
        await shot(stage, "mac-search-900-dark", appearance: .darkAqua)
        ui.preview = nil
        ui.query = ""

        // MARK: No places, location refused

        let (empty, _) = try WeatherTabFixture.store(seeded: false, scratch: scratch)
        let emptyUI = WeatherTabUIState()
        stage.show(WeatherTabHarness(store: empty, ui: emptyUI, scale: scale), size: NSSize(width: 900, height: Self.height))
        await stage.wait("refusing location shows the note") { empty.locationDenied }
        XCTAssertTrue(empty.pages.isEmpty)
        for look in Self.looks {
            await shot(stage, "mac-empty-900-\(look.suffix)", appearance: look.appearance)
        }
    }

    /// The same tab over live data: a real store fetching Open-Meteo,
    /// MeteoAlarm and NWS for real places, among them the awkward ones
    /// (across the date line, near local midnight, no air quality or
    /// warnings coverage, mid-ocean, Antarctica). Network; opt-in twice:
    ///
    ///     ORC_WEATHER_LIVE=1 ORC_WEATHER_SHOTS_OUT=<folder> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
    ///     swift test --filter WeatherTabRenderCheck/testRendersLiveData
    func testRendersLiveData() async throws {
        guard ProcessInfo.processInfo.environment["ORC_WEATHER_LIVE"] == "1",
              ProcessInfo.processInfo.environment["ORC_WEATHER_SHOTS_OUT"] != nil else {
            throw XCTSkip("set ORC_WEATHER_LIVE=1 and ORC_WEATHER_SHOTS_OUT")
        }
        let stage = try Stage(output: URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORC_WEATHER_SHOTS_OUT"]!, isDirectory: true))
        defer { stage.finish() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-weather-live-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let suite = "orc-weather-live-\(UUID().uuidString.prefix(8))"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "WeatherFahrenheit")

        // Saved places come from the real search, as the sidebar adds them.
        var saved: [WeatherPlace] = []
        for (query, country) in [("Cluj-Napoca", "Romania"), ("Milan", "Italy"), ("Denver", "United States"),
                                 ("Sfântu Gheorghe", "Romania"), ("Auckland", "New Zealand"), ("Honolulu", "United States"),
                                 ("Tokyo", "Japan")] {
            let found = try await WeatherClient.search(query)
            let place = try XCTUnwrap(found.first { $0.detail?.contains(country) == true } ?? found.first, "search \(query)")
            saved.append(place)
        }
        // UTC+14, the first place past midnight; Open-Meteo's search has no "Kiritimati".
        saved.append(WeatherPlace(id: "kiritimati", name: "Kiritimati", detail: "Line Islands, Kiribati", latitude: 1.87, longitude: -157.43))
        saved.append(WeatherPlace(id: "pacific", name: "Mid-Pacific", detail: "0°, 140°W", latitude: 0, longitude: -140))
        saved.append(WeatherPlace(id: "mcmurdo", name: "McMurdo Station", detail: "Antarctica", latitude: -77.846, longitude: 166.676))
        defaults.set(try JSONEncoder().encode(saved), forKey: "WeatherPlaces")
        let here = CLLocation(latitude: 44.4268, longitude: 26.1025)
        let store = WeatherStore(defaults: defaults, directory: scratch, locate: { .located(here) })
        let ui = WeatherTabUIState()
        let scale = TextScaleBox()
        stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale, liveMap: true), size: NSSize(width: 1440, height: Self.height))
        await stage.wait("every page is fetched", seconds: 90) {
            store.pages.count == saved.count + 1 && store.pages.allSatisfy { store.forecasts[$0.id] != nil || store.failures[$0.id] != nil }
        }
        let now = Date()
        for place in store.pages {
            guard let forecast = store.forecasts[place.id] else {
                XCTFail("\(place.name): \(store.failures[place.id] ?? "no forecast")")
                continue
            }
            // "Today" is the place's calendar day, and the strip starts at the hour now.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = forecast.timeZone
            let today = try XCTUnwrap(forecast.today(at: now), place.name)
            XCTAssertEqual(today.date, calendar.startOfDay(for: now), "\(place.name): today")
            let first = try XCTUnwrap(forecast.upcomingHours(from: now).first, place.name)
            XCTAssertTrue(first.time <= now && now.timeIntervalSince(first.time) < 3600, "\(place.name): first hour")
            stage.note("\(place.name): \(forecast.timeZoneID) local \(WeatherFormat.time(now, in: forecast.timeZone)), "
                       + "AQ \(forecast.airQuality.map { "\($0.index) \($0.scaleName)" } ?? "none"), "
                       + "alerts \(store.alerts[place.id]?.count ?? -1), normals \(store.normals[place.id] != nil)")
        }

        for place in store.pages {
            ui.pick(place.id, in: store)
            let slug = place.isCurrentLocation ? "bucharest" : place.name.lowercased().filter { $0.isLetter }
            await shot(stage, "live-\(slug)-1440-light", appearance: .aqua)
        }
        ui.pick(WeatherPlace.currentID, in: store)
        for width: CGFloat in [1440, 900] {
            stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale, liveMap: true), size: NSSize(width: width, height: Self.height))
            await shot(stage, "live-bucharest-\(Int(width))-dark", appearance: .darkAqua)
            scale.value = Self.bigger
            await shot(stage, "live-bucharest-\(Int(width))-light-bigger", appearance: .aqua)
            scale.value = 1
        }
        stage.show(WeatherTabHarness(store: store, ui: ui, scale: scale, liveMap: true), size: NSSize(width: 1440, height: Self.height))
        for name in ["Honolulu", "Kiritimati"] {
            guard let place = store.pages.first(where: { $0.name == name }) else { continue }
            ui.pick(place.id, in: store)
            ui.detail = WeatherDetailRequest(day: 0, metric: .conditions)
            await stage.wait("the day details sheet opens") { stage.window.attachedSheet != nil }
            await stage.pause(1)
            await shot(stage, "live-details-\(name.lowercased())-1440-light", appearance: .aqua)
            ui.detail = nil
            await stage.wait("the sheet closes") { stage.window.attachedSheet == nil }
        }
        // The map over live radar.
        ui.pick(WeatherPlace.currentID, in: store)
        ui.showingMap = true
        await stage.pause(6)
        await shot(stage, "live-map-1440-light", appearance: .aqua)
        ui.showingMap = false
    }

    /// What the window server shows of the off-screen window (and of its
    /// sheet, drawn where AppKit puts it): `cacheDisplay` draws neither the
    /// split view's glass columns nor a sheet (knowledge: core-animation-weather).
    private func shot(_ stage: Stage, _ name: String, appearance: NSAppearance.Name) async {
        stage.window.appearance = NSAppearance(named: appearance)
        await stage.settle()
        let window = stage.window
        guard let image = Self.capture(window) else { return XCTFail("\(name): no window capture") }
        var final = image
        if let sheet = window.attachedSheet, let sheetImage = Self.capture(sheet) {
            let scale = CGFloat(image.width) / window.frame.width
            let width = image.width, height = image.height
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(NSColor.black.withAlphaComponent(0.2).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let frame = sheet.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
            context.draw(sheetImage, in: CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                                width: frame.width * scale, height: frame.height * scale))
            final = context.makeImage() ?? image
        }
        let rep = NSBitmapImageRep(cgImage: final)
        guard let png = rep.representation(using: .png, properties: [:]) else { return XCTFail("\(name): no PNG") }
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ORC_WEATHER_SHOTS_OUT"]!).appendingPathComponent("\(name).png")
        XCTAssertNoThrow(try png.write(to: file))
        stage.note("shot \(file.lastPathComponent) (\(final.width)×\(final.height))")
    }

    private typealias WindowListCreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// `CGWindowListCreateImage`, unavailable to Swift since macOS 15 but
    /// still exported; a process may capture its own windows.
    private static func capture(_ window: NSWindow) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: WindowListCreateImage.self)
        // Including window (8); bounds ignore framing | best resolution (1 | 8).
        return create(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue()
    }
}

/// The text scale the harness applies (⇧⌘+ in the app).
@MainActor
final class TextScaleBox: ObservableObject {
    @Published var value: CGFloat = 1
}

/// What `ContentView` does for the Weather tab: its sidebar and pane in a
/// split view, the dock floating over the pane only, the map's frames from
/// the fixture.
struct WeatherTabHarness: View {
    @ObservedObject var store: WeatherStore
    @ObservedObject var ui: WeatherTabUIState
    @ObservedObject var scale: TextScaleBox
    /// The map's real frames (RainViewer) instead of the fixture's.
    var liveMap = false

    var body: some View {
        let split = NavigationSplitView {
            WeatherSidebar(store: store, ui: ui)
                .navigationSplitViewColumnWidth(270)
        } detail: {
            WeatherDetail(store: store, ui: ui)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaBar(edge: .bottom) {
                    AppShellTabsBar(items: AppTab.allCases.map { $0.shellItem() }, selection: .constant(.weather))
                }
        }
        .textScale(scale.value)
        if liveMap {
            split
        } else {
            split.environment(\.weatherMapTimeline) { _ in WeatherTabFixture.mapTimeline }
        }
    }
}
