import AppIntents
import WidgetKit

/// A place from the app's Weather tab, for the widget's "Place" setting.
struct WeatherPlaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Place"
    static let defaultQuery = WeatherPlaceQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WeatherPlaceQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WeatherPlaceEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [WeatherPlaceEntity] { all() }

    func defaultResult() async -> WeatherPlaceEntity? { all().first }

    private func all() -> [WeatherPlaceEntity] {
        (WeatherSnapshot.load()?.places ?? []).map {
            WeatherPlaceEntity(id: $0.id, name: $0.isCurrentLocation ? "My Location" : $0.name)
        }
    }
}

struct SelectWeatherPlace: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Place"
    static let description = IntentDescription("Which place the widget shows. My Location follows you.")

    @Parameter(title: "Place")
    var place: WeatherPlaceEntity?
}

struct WeatherEntry: TimelineEntry {
    let date: Date
    let place: WeatherPlace?
    let forecast: WeatherForecast?
    let units: WeatherUnits
}

/// Reads the app's shared forecast; refetches it when it's over half an
/// hour old (widgets may use the network), then lays out the next hours
/// so the temperature steps along with the forecast between reloads.
struct WeatherWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WeatherEntry {
        WeatherEntry(date: .now, place: nil, forecast: nil, units: WeatherUnits(fahrenheit: false))
    }

    func snapshot(for configuration: SelectWeatherPlace, in context: Context) async -> WeatherEntry {
        await entries(for: configuration, refresh: false).first ?? placeholder(in: context)
    }

    func timeline(for configuration: SelectWeatherPlace, in context: Context) async -> Timeline<WeatherEntry> {
        let list = await entries(for: configuration, refresh: true)
        return Timeline(entries: list, policy: .after(Date().addingTimeInterval(30 * 60)))
    }

    private func entries(for configuration: SelectWeatherPlace, refresh: Bool) async -> [WeatherEntry] {
        guard var snapshot = WeatherSnapshot.load() else {
            return [WeatherEntry(date: .now, place: nil, forecast: nil, units: WeatherUnits(fahrenheit: false))]
        }
        let units = WeatherUnits(fahrenheit: snapshot.fahrenheit)
        let place = snapshot.places.first { $0.id == configuration.place?.id } ?? snapshot.places.first
        var forecast = place.flatMap { snapshot.forecasts[$0.id] }
        if refresh, let place, forecast.map({ Date().timeIntervalSince($0.fetchedAt) > 30 * 60 }) ?? true,
           let fresh = try? await WeatherClient.forecast(latitude: place.latitude, longitude: place.longitude) {
            forecast = fresh
            snapshot.forecasts[place.id] = fresh
            snapshot.save(reloadWidgets: false)
        }
        let now = Date()
        let start = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now
        let steps = [now] + (0..<5).map { start.addingTimeInterval(Double($0) * 3600) }
        return steps.map { WeatherEntry(date: $0, place: place, forecast: forecast, units: units) }
    }
}

extension WeatherForecast {
    /// Temperature and condition at a moment: the observation for now, the
    /// hourly forecast later on.
    func conditions(at date: Date) -> (temperature: Double, code: Int, isDay: Bool) {
        if date.timeIntervalSince(fetchedAt) < 40 * 60 {
            return (current.temperature, current.code, current.isDay)
        }
        let hour = hourIndex(at: date).map { hourly[$0] }
        return (hour?.temperature ?? current.temperature, hour?.code ?? current.code, hour?.isDay ?? current.isDay)
    }
}
