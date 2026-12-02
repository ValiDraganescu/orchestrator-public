import Foundation

/// What the background illustration shows for a place right now: the
/// season where the place is (hemisphere + day of year in its time
/// zone), the light (from that day's sunrise and sunset) and the sky.
public struct SceneContext: Equatable, Sendable {
    public enum Season: String, CaseIterable, Sendable { case spring, summer, autumn, winter }
    public enum Phase: String, CaseIterable, Sendable { case dawn, day, dusk, night }

    public var season: Season
    public var phase: Phase
    public var kind: WeatherCondition.Kind
    /// Snow on the ground: winter, or it's snowing and near freezing.
    public var snowyGround: Bool
    /// Below 0 °C now: a dry winter scene turns to hoarfrost and ice.
    public var freezing = false

    /// Bundled clear-sky painting that replaces the drawn scene when present.
    public var assetName: String { "scene-\(season.rawValue)-\(phase.rawValue)" }

    /// The weather painted into the scene, when there's a painting for it.
    public enum PaintedSky: String, CaseIterable, Sendable {
        case rain, storm, fog, snow, frozen

        /// The painting carries the sky and the air itself, so no grey
        /// overlay, drifting clouds or fog layer goes on top. Frozen only
        /// changes the land: the clear-sky overlays still apply.
        public var carriesSky: Bool { self != .frozen }
    }

    public var paintedSky: PaintedSky? {
        switch kind {
        case .thunder: .storm
        case .drizzle, .rain, .sleet: .rain
        case .fog: .fog
        case .snow: .snow
        case .clear, .partlyCloudy, .cloudy: freezing && season == .winter ? .frozen : nil
        }
    }

    /// `scene-<season>-<phase>-<weather>`: the painting redone for the
    /// weather (Tools/paintings.py). Snow and hard frost exist for winter
    /// only, so a spring snowfall shows the winter snow painting.
    public var weatherAssetName: String? {
        paintedSky.map { sky in
            let s = sky == .snow || sky == .frozen ? Season.winter : season
            return "scene-\(s.rawValue)-\(phase.rawValue)-\(sky.rawValue)"
        }
    }

    public init(season: Season, phase: Phase, kind: WeatherCondition.Kind, snowyGround: Bool, freezing: Bool = false) {
        self.season = season
        self.phase = phase
        self.kind = kind
        self.snowyGround = snowyGround
        self.freezing = freezing
    }

    public init(forecast: WeatherForecast, latitude: Double, now: Date) {
        let season = Self.season(at: now, latitude: latitude, in: forecast.timeZone)
        let today = forecast.today(at: now)
        let condition = forecast.condition
        let snowing = condition.kind == .snow
        #if DEBUG
        // `-WeatherScene autumn,dusk,61[,-5]` forces a scene (season,phase[,WMO code[,°C]]) for checking the art.
        if let forced = UserDefaults.standard.string(forKey: "WeatherScene")?.split(separator: ","),
           forced.count >= 2, let s = Season(rawValue: String(forced[0])), let p = Phase(rawValue: String(forced[1])) {
            let kind = forced.count > 2 ? WeatherCondition(code: Int(forced[2]) ?? 0).kind : condition.kind
            let celsius = forced.count > 3 ? Double(forced[3]) ?? 10 : forecast.current.temperature
            self.init(season: s, phase: p, kind: kind, snowyGround: s == .winter || kind == .snow, freezing: celsius < 0)
            return
        }
        #endif
        self.init(season: season,
                  phase: Self.phase(at: now, sunrise: today?.actualSunrise, sunset: today?.actualSunset, isDay: forecast.current.isDay),
                  kind: condition.kind,
                  snowyGround: season == .winter && forecast.current.temperature < 4 || snowing && forecast.current.temperature < 2,
                  freezing: forecast.current.temperature < 0)
    }

    /// Meteorological seasons, flipped south of the equator. The tropics
    /// keep a green "summer" all year.
    public static func season(at date: Date, latitude: Double, in zone: TimeZone) -> Season {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let month = calendar.component(.month, from: date)
        if abs(latitude) < 23.4 { return .summer }
        let north: Season
        switch month {
        case 3...5: north = .spring
        case 6...8: north = .summer
        case 9...11: north = .autumn
        default: north = .winter
        }
        guard latitude < 0 else { return north }
        switch north {
        case .spring: return .autumn
        case .summer: return .winter
        case .autumn: return .spring
        case .winter: return .summer
        }
    }

    /// Dawn and dusk are the 45 minutes either side of sunrise / sunset.
    public static func phase(at now: Date, sunrise: Date?, sunset: Date?, isDay: Bool) -> Phase {
        guard let sunrise, let sunset else { return isDay ? .day : .night }
        let window: TimeInterval = 45 * 60
        if abs(now.timeIntervalSince(sunrise)) <= window { return .dawn }
        if abs(now.timeIntervalSince(sunset)) <= window { return .dusk }
        return now > sunrise && now < sunset ? .day : .night
    }
}
