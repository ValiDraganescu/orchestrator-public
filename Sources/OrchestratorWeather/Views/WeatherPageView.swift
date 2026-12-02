import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// One place's weather: its seasonal scene behind everything, the
/// location bar pinned on top, the big temperature, then the hourly
/// card resting on the bottom of the first screen and the rest below.
public struct WeatherPageView: View {
    public let place: WeatherPlace
    public let forecast: WeatherForecast?
    public let failure: String?
    public let units: WeatherUnits
    /// Shows the list button in the location bar.
    public var onShowList: (() -> Void)?
    public var refresh: (() async -> Void)?
    public var alerts: [WeatherAlert] = []
    public var normals: ClimateNormals?
    /// A row above the location bar (the search preview's Cancel / Add).
    public var header: AnyView?

    public init(place: WeatherPlace, forecast: WeatherForecast?, failure: String?, units: WeatherUnits, onShowList: (() -> Void)? = nil, refresh: (() async -> Void)? = nil, alerts: [WeatherAlert] = [], normals: ClimateNormals? = nil, header: AnyView? = nil) {
        self.place = place
        self.forecast = forecast
        self.failure = failure
        self.units = units
        self.onShowList = onShowList
        self.refresh = refresh
        self.alerts = alerts
        self.normals = normals
        self.header = header
    }

    @State private var scrollOffset: CGFloat = 0
    /// Height of the alerts card, so the hourly card can still rest on the
    /// bottom of the first screen with it above.
    @State private var alertsHeight: CGFloat = 0
    @State private var detail: WeatherDetailRequest?
    #if DEBUG
    private static var debugDetailShown = false
    #endif
    #if DEBUG
    // `-WeatherScrollY 900` (Simulator): open each page scrolled down, to check the modules.
    @State private var position = ScrollPosition(y: CGFloat(UserDefaults.standard.double(forKey: "WeatherScrollY")))
    #else
    @State private var position = ScrollPosition(edge: .top)
    #endif

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let now = timeline.date
            let scene = sceneContext(now)
            ZStack {
                WeatherSceneView(context: scene)
                Color.black.opacity(Double(min(max(scrollOffset, 0) / 900, 0.3))).ignoresSafeArea()
                VStack(spacing: 0) {
                    if let header { header }
                    locationBar(now)
                    if let forecast {
                        content(forecast, now: now)
                    } else {
                        placeholder
                    }
                }
            }
            .environment(\.weatherGlassTint, scene.glassTint)
        }
        .foregroundStyle(.white)
        .environment(\.openWeatherDetail) { detail = $0 }
        #if DEBUG
        // `-WeatherDetail 1,wind` (Simulator): open the first page's details on a day and chart.
        .task {
            guard !Self.debugDetailShown, forecast != nil,
                  let parts = UserDefaults.standard.string(forKey: "WeatherDetail")?.split(separator: ","),
                  parts.count == 2, let day = Int(parts[0]), let metric = WeatherMetric(rawValue: String(parts[1]))
            else { return }
            Self.debugDetailShown = true
            detail = WeatherDetailRequest(day: day, metric: metric)
        }
        #endif
        .sheet(item: $detail) { request in
            if let forecast {
                WeatherDayDetailView(forecast: forecast, normals: normals, units: units,
                                     day: request.day, metric: request.metric)
            }
        }
    }

    private func sceneContext(_ now: Date) -> SceneContext {
        guard let forecast else {
            return SceneContext(season: SceneContext.season(at: now, latitude: place.latitude, in: .current),
                                phase: .day, kind: .partlyCloudy, snowyGround: false)
        }
        return SceneContext(forecast: forecast, latitude: place.latitude, now: now)
    }

    // MARK: - Location bar

    private func locationBar(_ now: Date) -> some View {
        let compact = min(max((scrollOffset - 170) / 60, 0), 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: place.isCurrentLocation ? "location.fill" : "mappin.and.ellipse")
                    .scaledFont(.headline)
                Text(place.name)
                    .scaledFont(.title2.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if let onShowList {
                    Button(action: onShowList) {
                        Image(systemName: "line.3.horizontal")
                            .scaledFont(.title3.weight(.medium))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Locations")
                }
            }
            if let forecast {
                Text("\(units.temperature(forecast.current.temperature))  |  \(forecast.condition.name)")
                    .scaledFont(.subheadline.weight(.medium))
                    .opacity(compact)
                    .frame(height: 20 * compact, alignment: .top)
                    .clipped()
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 1)
    }

    // MARK: - Content

    private func content(_ forecast: WeatherForecast, now: Date) -> some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 14) {
                    WeatherHero(forecast: forecast, units: units, now: now)
                        .opacity(Double(1 - min(max(scrollOffset, 0) / 220, 1)))
                    // Leave the scene showing: the hourly card rests on the
                    // bottom of the first screen.
                    Spacer(minLength: 0)
                        .frame(height: max(geo.size.height - 430 - alertsHeight, 12))
                    // Only warnings go above the hourly card. Next-hour rain
                    // waits under it, so a wet hour doesn't cover the scene
                    // or push the hourly card off the first screen.
                    VStack(spacing: 14) {
                        let active = alerts.filter { $0.isActive(at: now) }
                        if !active.isEmpty { WeatherAlertsCard(alerts: active, timeZone: forecast.timeZone) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { alertsHeight = $0 }
                    HourlyForecastCard(forecast: forecast, units: units, now: now)
                    NextHourCard(forecast: forecast, units: units, now: now)
                    DailyForecastCard(forecast: forecast, units: units, now: now)
                    PrecipitationMapCard(place: place, forecast: forecast, units: units)
                    WeatherTilesSection(forecast: forecast, normals: normals, units: units, now: now)
                    OpenMeteoCredit(forecast: forecast)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 70)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                scrollOffset = offset
            }
            .refreshable { await refresh?() }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 14) {
            Spacer()
            if let failure {
                Image(systemName: "exclamationmark.icloud").scaledFont(.largeTitle)
                Text(failure).scaledFont(.callout).multilineTextAlignment(.center)
                if let refresh {
                    Button("Try Again") { Task { await refresh() } }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView().tint(.white)
            }
            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }

    /// "Tuesday, 09:50" in the place's time zone.
    public static func dateLine(_ date: Date, in zone: TimeZone) -> String {
        let weekday = date.formatted(Date.FormatStyle(timeZone: zone).weekday(.wide))
        let time = WeatherFormat.time(date, in: zone)
        return "\(weekday), \(time)"
    }
}

/// The page's top: the date line, the big temperature, the condition and
/// today's Min / Max, over the sky.
public struct WeatherHero: View {
    let forecast: WeatherForecast
    let units: WeatherUnits
    let now: Date
    /// The Mac's page has no location bar: the place's name goes under
    /// the date line, with its pin (or arrow) before the date.
    let place: WeatherPlace?

    public init(forecast: WeatherForecast, units: WeatherUnits, now: Date, place: WeatherPlace? = nil) {
        self.forecast = forecast
        self.units = units
        self.now = now
        self.place = place
    }

    public var body: some View {
        let today = forecast.today(at: now)
        let condition = forecast.condition
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let place {
                    Image(systemName: place.isCurrentLocation ? "location.fill" : "mappin.and.ellipse")
                        .scaledFont(.caption.weight(.semibold))
                }
                Text(WeatherPageView.dateLine(now, in: forecast.timeZone))
            }
            .scaledFont(.subheadline.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            if let place {
                Text(place.name)
                    .scaledFont(.title.weight(.medium))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            HStack(alignment: .center) {
                BigTemperature(value: Int(units.degrees(forecast.current.temperature).rounded()))
                Spacer(minLength: 8)
                VStack(spacing: 8) {
                    Image(systemName: condition.symbol(isDay: forecast.current.isDay).replacingOccurrences(of: ".fill", with: ""))
                        .scaledFont(.system(size: 30, weight: .light))
                    Text(condition.name)
                        .scaledFont(.callout)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 120)
                }
                .padding(.trailing, 6)
            }
            if let today {
                HStack(spacing: 14) {
                    Text("\(Text("Min ").foregroundStyle(.white.opacity(0.7)))\(units.temperature(today.low))")
                    Text("\(Text("Max ").foregroundStyle(.white.opacity(0.7)))\(units.temperature(today.high))")
                }
                .scaledFont(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .weatherPanel(cornerRadius: 20)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

/// Open-Meteo's credit (CC BY 4.0 requires it) and when the forecast was fetched.
public struct OpenMeteoCredit: View {
    let forecast: WeatherForecast

    public init(forecast: WeatherForecast) { self.forecast = forecast }

    public var body: some View {
        VStack(spacing: 4) {
            Link("Weather data by Open-Meteo.com", destination: URL(string: "https://open-meteo.com/")!)
                .scaledFont(.caption.weight(.medium))
            Text("Updated \(forecast.fetchedAt.formatted(date: .omitted, time: .shortened))")
                .scaledFont(.caption2)
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.top, 8)
    }
}

/// The hero number: thin, huge, fading out towards its foot.
private struct BigTemperature: View {
    public let value: Int

    public var body: some View {
        HStack(alignment: .top, spacing: 2) {
            Text("\(value)")
                .scaledFont(.system(size: 132, weight: .thin))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.95), .white.opacity(0.25)],
                                                startPoint: .top, endPoint: .bottom))
            Text("°")
                .scaledFont(.system(size: 64, weight: .light))
                .padding(.top, 14)
        }
        .frame(height: 130)
    }
}

