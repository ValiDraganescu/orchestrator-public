import Foundation

/// A WMO weather code (what Open-Meteo returns) as a name, an SF Symbol
/// and the kind of sky the background paints.
public struct WeatherCondition {
    public enum Kind: CaseIterable, Sendable { case clear, partlyCloudy, cloudy, fog, drizzle, rain, sleet, snow, thunder }

    public let code: Int

    public var kind: Kind {
        switch code {
        case 0, 1: return .clear
        case 2: return .partlyCloudy
        case 3: return .cloudy
        case 45, 48: return .fog
        case 51, 53, 55: return .drizzle
        case 56, 57, 66, 67: return .sleet
        case 61, 63, 65, 80, 81, 82: return .rain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .thunder
        default: return .cloudy
        }
    }

    public var name: String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly Clear"
        case 2: return "Partly Cloudy"
        case 3: return "Cloudy"
        case 45: return "Foggy"
        case 48: return "Freezing Fog"
        case 51: return "Light Drizzle"
        case 53, 55: return "Drizzle"
        case 56, 57: return "Freezing Drizzle"
        case 61: return "Light Rain"
        case 63: return "Rain"
        case 65: return "Heavy Rain"
        case 66, 67: return "Freezing Rain"
        case 71: return "Light Snow"
        case 73: return "Snow"
        case 75: return "Heavy Snow"
        case 77: return "Flurries"
        case 80, 81: return "Showers"
        case 82: return "Heavy Showers"
        case 85, 86: return "Snow Showers"
        case 95: return "Thunderstorms"
        case 96, 99: return "Thunderstorms with Hail"
        default: return "Cloudy"
        }
    }

    public func symbol(isDay: Bool) -> String {
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1: return isDay ? "sun.max.fill" : "moon.fill"
        case 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55: return "cloud.drizzle.fill"
        case 56, 57, 66, 67: return "cloud.sleet.fill"
        case 61, 63: return "cloud.rain.fill"
        case 65, 82: return "cloud.heavyrain.fill"
        case 80, 81: return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 95, 96, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    /// How hard it comes down, from the forecast amount rather than the
    /// code: the code is the model's worst guess for the hour or day, so a
    /// "rain" hour with 0.1 mm reads as drizzle and 6 mm as a downpour.
    public enum Intensity {
        case light, moderate, heavy

        /// mm in one hour (WMO: light < 2.5 mm/h, heavy ≥ 7.6 mm/h; the
        /// light band starts at 0.5 so a trace reads as drizzle).
        public static func hourly(_ mm: Double) -> Intensity {
            mm < 0.5 ? .light : mm < 4 ? .moderate : .heavy
        }

        /// mm over a day.
        public static func daily(_ mm: Double) -> Intensity {
            mm < 2 ? .light : mm < 15 ? .moderate : .heavy
        }
    }

    /// The symbol with rain drawn as heavy as the forecast amount says:
    /// drizzle, rain or a downpour; a storm with little rain is just the bolt.
    public func symbol(isDay: Bool, intensity: Intensity) -> String {
        switch kind {
        case .drizzle, .rain:
            switch intensity {
            case .light: return "cloud.drizzle.fill"
            case .moderate:
                if [80, 81, 82].contains(code) { return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill" }
                return "cloud.rain.fill"
            case .heavy: return "cloud.heavyrain.fill"
            }
        case .thunder:
            return intensity == .light ? "cloud.bolt.fill" : "cloud.bolt.rain.fill"
        default:
            return symbol(isDay: isDay)
        }
    }

    public var isPrecipitation: Bool {
        switch kind {
        case .drizzle, .rain, .sleet, .snow, .thunder: return true
        default: return false
        }
    }

    /// "Partly cloudy" for sentences ("Partly cloudy conditions …").
    public var sentenceName: String {
        let lower = name.lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}
