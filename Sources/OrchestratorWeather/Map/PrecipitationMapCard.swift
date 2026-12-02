import MapKit
import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// The page's map module: the latest radar around the place; tap it for
/// the map with the timeline and the other layers (`openWeatherMap` when
/// the app sets it, as the Mac does to show it in its pane; otherwise the
/// iPhone's full-screen cover).
public struct PrecipitationMapCard: View {
    public let place: WeatherPlace
    public let forecast: WeatherForecast
    public let units: WeatherUnits

    public init(place: WeatherPlace, forecast: WeatherForecast, units: WeatherUnits) {
        self.place = place
        self.forecast = forecast
        self.units = units
    }

    @Environment(\.weatherMapPins) private var allPins
    @Environment(\.openWeatherMap) private var openMap
    @Environment(\.weatherMapTimeline) private var loadTimeline
    @State private var latest: WeatherMapFrame?
    #if DEBUG
    // `-WeatherShowMap YES` (Simulator): open on the full-screen map.
    @State private var showingMap = UserDefaults.standard.bool(forKey: "WeatherShowMap")
    #else
    @State private var showingMap = false
    #endif

    public var body: some View {
        Button { if let openMap { openMap() } else { showingMap = true } } label: {
            VStack(alignment: .leading, spacing: 10) {
                WeatherCardTitle(title: "Precipitation", systemImage: "umbrella.fill")
                WeatherRadarMap(center: center, span: 450_000, frame: latest,
                                opacity: WeatherMapLayer.precipitation.opacity, pins: pins, interactive: false)
                    .frame(height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .scaledFont(.footnote.weight(.bold))
                            .padding(8)
                            .background(Circle().fill(.black.opacity(0.5)))
                            .padding(8)
                    }
                    .allowsHitTesting(false)
                Text(summary).scaledFont(.footnote)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .weatherPanel()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the weather map")
        .task {
            let timeline = await loadTimeline(.precipitation)
            latest = timeline.frames.indices.contains(timeline.nowIndex) ? timeline.frames[timeline.nowIndex] : nil
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showingMap) {
            WeatherMapScreen(place: place, timeZone: forecast.timeZone, units: units, pins: pins)
        }
        #endif
    }

    private var center: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
    }

    /// The saved places, or just this one (a search preview isn't saved).
    private var pins: [WeatherMapPin] {
        if allPins.contains(where: { $0.id == place.id }) { return allPins }
        return [WeatherMapPin(id: place.id, name: place.name, coordinate: center,
                              temperature: units.temperature(forecast.current.temperature),
                              isCurrentLocation: place.isCurrentLocation)] + allPins
    }

    /// The next hours' rain in a sentence, like the stock card's caption,
    /// by the Hourly card's rule on the same hours (D15: before it, this
    /// card took any hour with a 50% chance, whatever its code, and said
    /// "No precipitation" beside an hourly "Rain expected").
    public static func summary(_ forecast: WeatherForecast, now: Date) -> String {
        let zone = forecast.timeZone
        switch forecast.precipitationOutlook(from: now) {
        case .ongoing(_, let endsAt):
            guard let endsAt else { return "Precipitation expected to continue for the next 24 hours." }
            return "Precipitation expected to end \(HourlyForecastCard.around(endsAt, now: now, in: zone))."
        case .starts(_, let at):
            if at <= now.addingTimeInterval(3600) { return "Precipitation likely in the next hour." }
            return "Precipitation likely \(HourlyForecastCard.around(at, now: now, in: zone))."
        case .none:
            return "No precipitation expected in the next 24 hours."
        }
    }

    private var summary: String { Self.summary(forecast, now: .now) }
}

extension EnvironmentValues {
    /// Opens the weather map for the page's place, in place of the iPhone's
    /// full-screen cover (the Mac shows it in its detail pane).
    @Entry public var openWeatherMap: (() -> Void)? = nil
}
