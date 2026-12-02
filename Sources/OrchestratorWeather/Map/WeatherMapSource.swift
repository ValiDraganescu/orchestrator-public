import Foundation
import SwiftUI

/// What the weather map shows. Precipitation is RainViewer radar for the
/// past two hours, then WeatherAPI.com's hourly forecast; temperature and
/// wind are forecast only. Neither service needs a key (both are free for
/// personal use and ask for a credit, shown on the map).
public enum WeatherMapLayer: String, CaseIterable, Identifiable {
    case precipitation, temperature, wind

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .precipitation: "Precipitation"
        case .temperature: "Temperature"
        case .wind: "Wind"
        }
    }

    public var systemImage: String {
        switch self {
        case .precipitation: "umbrella.fill"
        case .temperature: "thermometer.medium"
        case .wind: "wind"
        }
    }

    /// WeatherAPI.com's tile path for the layer.
    fileprivate var forecastPath: String {
        switch self {
        case .precipitation: "precip"
        case .temperature: "tmp2m"
        case .wind: "wind"
        }
    }

    /// How see-through the layer is over the map.
    public var opacity: Double {
        switch self {
        case .precipitation: 0.85
        case .temperature, .wind: 0.6
        }
    }
}

/// One moment on the map's timeline: a radar picture or a forecast hour.
public struct WeatherMapFrame: Hashable, Identifiable {
    public enum Source: Hashable {
        /// RainViewer's path for the frame, e.g. `/v2/radar/0297a3cc0c22`.
        case radar(path: String, host: String)
        case forecast(layer: WeatherMapLayer)
    }

    public let date: Date
    public let source: Source

    public init(date: Date, source: Source) {
        self.date = date
        self.source = source
    }

    public var id: String { "\(date.timeIntervalSince1970)-\(source)" }
    public var isRadar: Bool { if case .radar = source { true } else { false } }

    /// Deepest zoom the service draws; the overlay enlarges beyond it.
    public var maxZoom: Int { isRadar ? 7 : 6 }
    /// RainViewer serves 512 px tiles (a quarter of the requests, which
    /// matters under its 100-a-minute limit); WeatherAPI only 256.
    public var tileSize: Int { isRadar ? 512 : 256 }

    /// WeatherAPI paints "no rain" and "calm" near-white; those tiles get
    /// their pale pixels made see-through so the map shows under them.
    public var clearsPaleColors: Bool {
        if case .forecast(let layer) = source { return layer != .temperature }
        return false
    }

    public func tileURL(z: Int, x: Int, y: Int) -> URL? {
        switch source {
        case .radar(let path, let host):
            // Colour scheme 2 (Universal Blue, the only one on the free
            // API), smoothed, snow shown in its own colours.
            return URL(string: "\(host)\(path)/512/\(z)/\(x)/\(y)/2/1_1.png")
        case .forecast(let layer):
            let stamp = Self.utcHour.string(from: date)
            return URL(string: "https://weathermaps.weatherapi.com/\(layer.forecastPath)/tiles/\(stamp)/\(z)/\(x)/\(y).png")
        }
    }

    private static let utcHour: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHH"
        return formatter
    }()
}

/// The frames for a layer, oldest first, and which one is "now".
public struct WeatherMapTimeline: Equatable {
    public var frames: [WeatherMapFrame]
    public var nowIndex: Int

    public static let forecastHours = 24

    public init(frames: [WeatherMapFrame], nowIndex: Int) {
        self.frames = frames
        self.nowIndex = nowIndex
    }

    public static func load(_ layer: WeatherMapLayer, now: Date = .now) async -> WeatherMapTimeline {
        let radar = layer == .precipitation ? await radarFrames() : []
        // Forecast hours start where the radar ends (or at this hour).
        var hour = Calendar(identifier: .gregorian).dateInterval(of: .hour, for: now)?.start ?? now
        if let last = radar.last?.date { while hour <= last { hour += 3600 } }
        let forecast = (0..<forecastHours).map {
            WeatherMapFrame(date: hour + Double($0) * 3600, source: .forecast(layer: layer))
        }
        let nowIndex = radar.isEmpty ? 0 : radar.count - 1
        return WeatherMapTimeline(frames: radar + forecast, nowIndex: nowIndex)
    }

    /// RainViewer's last two hours, every 10 minutes. Empty when the
    /// service is down: the map then shows the forecast alone.
    private static func radarFrames() async -> [WeatherMapFrame] {
        struct Maps: Decodable {
            struct Radar: Decodable { let past: [Frame] }
            struct Frame: Decodable { let time: TimeInterval; let path: String }
            let host: String
            let radar: Radar
        }
        guard let url = URL(string: "https://api.rainviewer.com/public/weather-maps.json"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let maps = try? JSONDecoder().decode(Maps.self, from: data) else { return [] }
        return maps.radar.past.map {
            WeatherMapFrame(date: Date(timeIntervalSince1970: $0.time), source: .radar(path: $0.path, host: maps.host))
        }
    }
}

/// The colour key under the map, in the user's units.
public struct WeatherMapLegend {
    public let colors: [Color]
    public let labels: [String]

    public static func `for`(_ layer: WeatherMapLayer, units: WeatherUnits) -> WeatherMapLegend {
        switch layer {
        case .precipitation:
            return WeatherMapLegend(
                colors: [Color(red: 0.62, green: 0.82, blue: 1), Color(red: 0.0, green: 0.52, blue: 1),
                         Color(red: 0.98, green: 0.80, blue: 0.0), Color(red: 1, green: 0.52, blue: 0.0),
                         Color(red: 1, green: 0.27, blue: 0.0)],
                labels: ["Light", "Moderate", "Heavy", "Extreme"])
        case .temperature:
            // WeatherAPI's scale: −50 navy … 0 cyan, 10 green, 20 yellow, 40 red (°C).
            let stops: [Double] = [-20, 0, 10, 20, 30, 40]
            return WeatherMapLegend(
                colors: [Color(red: 0.0, green: 0.45, blue: 1), Color(red: 0.55, green: 0.95, blue: 1),
                         Color(red: 0.45, green: 0.95, blue: 0.45), Color(red: 1, green: 0.95, blue: 0.0),
                         Color(red: 1, green: 0.55, blue: 0.0), Color(red: 1, green: 0.0, blue: 0.0)],
                labels: stops.map { units.temperature($0) })
        case .wind:
            // WeatherAPI's scale is in knots: blue to 34, yellow 41, orange 56, red 64, purple 100+.
            let knots: [Double] = [0, 20, 40, 60, 90]
            return WeatherMapLegend(
                colors: [Color(white: 0.95), Color(red: 0.2, green: 0.58, blue: 1), Color(red: 1, green: 0.85, blue: 0.0),
                         Color(red: 0.92, green: 0.0, blue: 0.0), Color(red: 0.55, green: 0.0, blue: 0.5)],
                labels: knots.map { units.windSpeed($0 * 1.852) } + [units.windUnit])
        }
    }
}
