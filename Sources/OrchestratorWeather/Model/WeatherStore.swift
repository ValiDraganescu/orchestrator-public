import CoreLocation
import Foundation
#if canImport(OrchestratorShared)
import OrchestratorShared
#endif

/// The Weather tab's state: the saved cities, the My Location page, the
/// last forecast per place (cached on disk so the tab opens instantly,
/// refreshed when older than 10 minutes), the page on screen and the
/// temperature unit.
@MainActor
public final class WeatherStore: ObservableObject {
    @Published public private(set) var places: [WeatherPlace]
    @Published public private(set) var currentPlace: WeatherPlace?
    @Published public private(set) var forecasts: [String: WeatherForecast]
    @Published public private(set) var failures: [String: String] = [:]
    /// The usual high / low / rain for each place's dates.
    @Published public private(set) var normals: [String: ClimateNormals]
    /// Active severe-weather warnings per place.
    @Published public private(set) var alerts: [String: [WeatherAlert]] = [:]
    @Published public private(set) var locationDenied = false
    @Published public var selectedID: String? {
        didSet { defaults.set(selectedID, forKey: Keys.selected) }
    }
    @Published public var fahrenheit: Bool {
        didSet { defaults.set(fahrenheit, forKey: Keys.fahrenheit); shareSnapshot() }
    }

    public var units: WeatherUnits { WeatherUnits(fahrenheit: fahrenheit) }

    /// The pages in order: My Location first, then the saved cities.
    public var pages: [WeatherPlace] { (currentPlace.map { [$0] } ?? []) + places }

    private enum Keys {
        public static let places = "WeatherPlaces"
        public static let current = "WeatherCurrentPlace"
        public static let selected = "WeatherSelectedPlace"
        public static let fahrenheit = "WeatherFahrenheit"
    }

    private static let staleAfter: TimeInterval = 10 * 60
    private let defaults: UserDefaults
    private let locate: @MainActor () async -> WeatherLocationFix
    /// Off for a store built from fixtures (the Mac's render checks): no
    /// forecast, warning, normals or search request leaves the app.
    public let fetches: Bool
    private let cacheURL: URL
    private let normalsURL: URL
    private let alertsURL: URL
    private var inFlight: Set<String> = []
    private var alertsFetchedAt: [String: Date] = [:]

    /// What the iPhone does with every fetch of a place's warnings
    /// (marks them seen for its notifier, syncs the red-warning Live
    /// Activity): `fetched` is that place's, `all` every page's.
    public var onAlertsFetched: (@MainActor (_ fetched: [WeatherAlert], _ all: [String: [WeatherAlert]]) async -> Void)?

    /// `defaults` and `directory` (the caches' folder) default to the
    /// app's own; `locate` to CoreLocation. A test gives its own of each.
    public init(defaults: UserDefaults = .standard, directory: URL? = nil,
                locate: (@MainActor () async -> WeatherLocationFix)? = nil, fetches: Bool = true) {
        self.defaults = defaults
        self.fetches = fetches
        if let locate {
            self.locate = locate
        } else {
            let locator = LocationProvider()
            self.locate = { await locator.fix() }
        }
        cacheURL = Self.supportFile("weather-cache.json", in: directory)
        normalsURL = Self.supportFile("weather-normals.json", in: directory)
        alertsURL = Self.supportFile("weather-alerts.json", in: directory)
        places = Self.decode([WeatherPlace].self, defaults.data(forKey: Keys.places)) ?? []
        currentPlace = Self.decode(WeatherPlace.self, defaults.data(forKey: Keys.current))
        forecasts = Self.decode([String: WeatherForecast].self, try? Data(contentsOf: cacheURL)) ?? [:]
        normals = Self.decode([String: ClimateNormals].self, try? Data(contentsOf: normalsURL)) ?? [:]
        alerts = Self.decode([String: [WeatherAlert]].self, try? Data(contentsOf: alertsURL)) ?? [:]
        selectedID = defaults.string(forKey: Keys.selected)
        if defaults.object(forKey: Keys.fahrenheit) == nil {
            fahrenheit = Locale.current.measurementSystem == .us
        } else {
            fahrenheit = defaults.bool(forKey: Keys.fahrenheit)
        }
        if selectedID == nil || !pages.contains(where: { $0.id == selectedID }) {
            selectedID = pages.first?.id
        }
        shareSnapshot()
    }

    // MARK: - Refresh

    /// Fetch every page whose forecast is stale (or all, forced). The saved
    /// places don't wait for the location: locating can take until the user
    /// answers the permission prompt (or 15 s indoors).
    public func refreshAll(force: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for place in places {
                group.addTask { await self.refresh(place, force: force) }
            }
            group.addTask {
                await self.updateCurrentLocation()
                if let current = await self.currentPlace { await self.refresh(current, force: force) }
            }
        }
    }

    public func refresh(_ place: WeatherPlace, force: Bool) async {
        let now = Date()
        let forecastFresh = !force && forecasts[place.id].map { now.timeIntervalSince($0.fetchedAt) < Self.staleAfter } == true
        let alertsFresh = !force && alertsFetchedAt[place.id].map { now.timeIntervalSince($0) < Self.staleAfter } == true
        if forecastFresh && alertsFresh { return }
        guard fetches, inFlight.insert(place.id).inserted else { return }
        defer { inFlight.remove(place.id) }
        async let alertsFetch: [WeatherAlert]? = alertsFresh ? nil
            : WeatherAlertsClient.alerts(latitude: place.latitude, longitude: place.longitude)
        async let normalsFetch: Void = refreshNormals(place)
        if !forecastFresh {
            do {
                forecasts[place.id] = try await WeatherClient.forecast(latitude: place.latitude, longitude: place.longitude)
                failures[place.id] = nil
                saveForecasts()
            } catch {
                if (error as? URLError)?.code != .cancelled { failures[place.id] = error.localizedDescription }
            }
        }
        // nil: fresh, or the feed failed. Either way the saved warnings
        // stay, and a failed feed is asked again on the next refresh.
        if let fetched = await alertsFetch {
            alerts[place.id] = fetched
            alertsFetchedAt[place.id] = Date()
            saveAlerts()
            await onAlertsFetched?(fetched, alerts)
        }
        await normalsFetch
    }

    private func refreshNormals(_ place: WeatherPlace) async {
        if let known = normals[place.id], known.fits(latitude: place.latitude, longitude: place.longitude) { return }
        guard let fetched = try? await WeatherClient.normals(latitude: place.latitude, longitude: place.longitude)
        else { return }
        normals[place.id] = fetched
        let keep = Set(pages.map(\.id))
        try? JSONEncoder().encode(normals.filter { keep.contains($0.key) }).write(to: normalsURL, options: .atomic)
    }

    private func updateCurrentLocation() async {
        let fix = await locate()
        guard case .located(let location) = fix else {
            locationDenied = fix == .denied
            if locationDenied, currentPlace != nil {
                currentPlace = nil
                defaults.removeObject(forKey: Keys.current)
                if selectedID == WeatherPlace.currentID { selectedID = pages.first?.id }
            }
            return
        }
        locationDenied = false
        let previous = currentPlace
        let moved = previous.map {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: location) > 1_000
        } ?? true
        guard moved else { return }
        // A fixture store (`fetches: false`) never asks Apple's geocoder either.
        let named = fetches ? await LocationNamer.name(for: location) : nil
        let name = named ?? previous?.name ?? "My Location"
        let place = WeatherPlace(id: WeatherPlace.currentID, name: name, detail: nil,
                                 latitude: location.coordinate.latitude,
                                 longitude: location.coordinate.longitude)
        currentPlace = place
        forecasts[place.id] = nil   // a forecast for where we were is wrong now
        defaults.set(try? JSONEncoder().encode(place), forKey: Keys.current)
        if selectedID == nil { selectedID = place.id }
    }

    // MARK: - Editing the list

    public func contains(_ place: WeatherPlace) -> Bool { places.contains { $0.id == place.id } }

    public func add(_ place: WeatherPlace, forecast: WeatherForecast?) {
        if !contains(place) {
            places.append(place)
            savePlaces()
        }
        if let forecast { forecasts[place.id] = forecast; saveForecasts() }
        selectedID = place.id
        Task { await refresh(place, force: false) }
    }

    public func remove(atOffsets offsets: IndexSet) {
        let removed = offsets.map { places[$0].id }
        places.remove(atOffsets: offsets)
        removed.forEach { forecasts[$0] = nil; alerts[$0] = nil; normals[$0] = nil }
        if let selectedID, removed.contains(selectedID) { self.selectedID = pages.first?.id }
        savePlaces()
        saveForecasts()
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        places.move(fromOffsets: source, toOffset: destination)
        savePlaces()
    }

    // MARK: - Storage

    nonisolated private static var defaultAlertsURL: URL { supportFile("weather-alerts.json", in: nil) }

    /// The iPhone: Application Support itself (where the caches always
    /// were). The Mac: `<App Support>/<namespace>/Weather`, so Orchestrator
    /// Lab and the test app keep their own.
    nonisolated private static func supportFile(_ name: String, in directory: URL?) -> URL {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if canImport(OrchestratorShared)
        dir = dir.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("Weather", isDirectory: true)
        #endif
        if let directory { dir = directory }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    /// The warnings last saved, by the app or the background check.
    nonisolated public static func savedAlerts() -> [String: [WeatherAlert]] {
        decode([String: [WeatherAlert]].self, try? Data(contentsOf: defaultAlertsURL)) ?? [:]
    }

    nonisolated public static func storeAlerts(_ alerts: [String: [WeatherAlert]]) {
        try? JSONEncoder().encode(alerts).write(to: defaultAlertsURL, options: .atomic)
    }

    private func saveAlerts() {
        let keep = Set(pages.map(\.id))
        try? JSONEncoder().encode(alerts.filter { keep.contains($0.key) }).write(to: alertsURL, options: .atomic)
    }

    private func savePlaces() {
        defaults.set(try? JSONEncoder().encode(places), forKey: Keys.places)
        shareSnapshot()
    }

    private func saveForecasts() {
        let keep = Set(pages.map(\.id))
        let data = try? JSONEncoder().encode(forecasts.filter { keep.contains($0.key) })
        try? data?.write(to: cacheURL, options: .atomic)
        shareSnapshot()
    }

    /// Pages, forecasts and unit for the widgets and the background check
    /// (iPhone only: the Mac has neither).
    private func shareSnapshot() {
        #if os(iOS)
        let keep = Set(pages.map(\.id))
        WeatherSnapshot(places: pages, forecasts: forecasts.filter { keep.contains($0.key) },
                        fahrenheit: fahrenheit).save()
        #endif
    }

    nonisolated private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
