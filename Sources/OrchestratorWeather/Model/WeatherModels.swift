import Foundation

/// A place the Weather tab shows: the device's own location
/// (`currentID`) or a city the user added from search.
public struct WeatherPlace: Codable, Identifiable, Hashable {
    public static let currentID = "current"

    public var id: String
    public var name: String
    /// "Region, Country" under the name in search results.
    public var detail: String?
    public var latitude: Double
    public var longitude: Double

    public init(id: String, name: String, detail: String? = nil, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.detail = detail
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isCurrentLocation: Bool { id == Self.currentID }
}

/// One fetched forecast for a place. Every time is an absolute `Date`;
/// display goes through `timeZone` (the place's, not the phone's).
public struct WeatherForecast: Codable {
    public var fetchedAt: Date
    public var timeZoneID: String
    public var current: CurrentConditions
    /// Hourly from yesterday 00:00 (local) through the last forecast day.
    public var hourly: [HourForecast]
    /// Daily from yesterday through the last forecast day.
    public var daily: [DayForecast]
    public var airQuality: AirQuality?
    /// Precipitation every 15 minutes for the next few hours (real
    /// 15-minute data in Europe and North America, interpolated elsewhere).
    public var minutely: [MinuteForecast]?

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    public var condition: WeatherCondition { WeatherCondition(code: current.code) }

    /// Index of the hour containing `now`.
    public func hourIndex(at now: Date) -> Int? {
        hourly.lastIndex { $0.time <= now }
    }

    public func upcomingHours(from now: Date, count: Int = 25) -> [HourForecast] {
        let start = hourIndex(at: now) ?? 0
        guard start < hourly.count else { return [] }
        return Array(hourly[start..<min(hourly.count, start + count)])
    }

    /// The next 24 hours' rain, snow or storm by one rule, so the Hourly
    /// card and the Precipitation map card never disagree (D15): now wet →
    /// the first dry hour after now; now dry → the first later hour whose
    /// code is precipitation with a chance of at least 40% (a missing
    /// chance counts as likely).
    public func precipitationOutlook(from now: Date) -> PrecipitationOutlook {
        let hours = upcomingHours(from: now)
        if condition.isPrecipitation {
            let dry = hours.dropFirst().first { !WeatherCondition(code: $0.code).isPrecipitation }
            return .ongoing(condition, endsAt: dry?.time)
        }
        if let wet = hours.dropFirst().first(where: {
            WeatherCondition(code: $0.code).isPrecipitation && ($0.precipitationProbability ?? 100) >= 40
        }) {
            return .starts(WeatherCondition(code: wet.code), at: wet.time)
        }
        return .none
    }

    /// Today first, then the following days (up to 10).
    public func days(from now: Date) -> [DayForecast] {
        let start = daily.lastIndex { $0.date <= now } ?? 0
        guard start < daily.count else { return [] }
        return Array(daily[start...].prefix(10))
    }

    public func today(at now: Date) -> DayForecast? { days(from: now).first }

    public func precipitationLast24h(at now: Date) -> Double {
        hourly.filter { $0.time > now.addingTimeInterval(-86_400) && $0.time <= now }
            .reduce(0) { $0 + $1.precipitation }
    }
}

public struct CurrentConditions: Codable {
    public var time: Date
    public var temperature: Double
    public var apparentTemperature: Double
    public var humidity: Double
    public var dewPoint: Double
    public var precipitation: Double
    /// hPa, sea level.
    public var pressure: Double
    /// km/h.
    public var windSpeed: Double
    /// Degrees the wind comes from.
    public var windDirection: Double
    public var windGusts: Double
    /// Metres.
    public var visibility: Double
    public var uvIndex: Double
    public var cloudCover: Double
    public var code: Int
    public var isDay: Bool
}

public struct HourForecast: Codable, Hashable {
    public var time: Date
    public var temperature: Double
    public var code: Int
    public var isDay: Bool
    public var precipitationProbability: Double?
    public var precipitation: Double
    public var uvIndex: Double
    public var pressure: Double?
    // For the day details' charts; optional so older caches still decode.
    public var apparentTemperature: Double?
    public var humidity: Double?
    public var dewPoint: Double?
    /// km/h.
    public var windSpeed: Double?
    public var windGusts: Double?
    public var windDirection: Double?
    /// Metres.
    public var visibility: Double?
}

public struct MinuteForecast: Codable, Hashable {
    /// Start of the 15-minute step.
    public var time: Date
    /// mm in the 15 minutes.
    public var precipitation: Double
}

/// What `WeatherForecast.precipitationOutlook(from:)` found.
public enum PrecipitationOutlook {
    /// It is wet now; `endsAt` is the first dry hour, nil when none is in the next 24.
    case ongoing(WeatherCondition, endsAt: Date?)
    /// Dry now; wet from this hour.
    case starts(WeatherCondition, at: Date)
    /// Dry for the next 24 hours.
    case none
}

/// A day with no sunrise or sunset at a polar place.
public enum PolarSun: Equatable {
    /// Midnight sun: the sun is up the whole day.
    case alwaysUp
    /// Polar night: the sun never rises.
    case neverUp
}

public struct DayForecast: Codable, Hashable {
    /// Local midnight of the day.
    public var date: Date
    public var code: Int
    public var high: Double
    public var low: Double
    public var sunrise: Date?
    public var sunset: Date?
    public var uvMax: Double
    public var precipitationSum: Double
    public var precipitationProbability: Double?
}

public struct AirQuality: Codable {
    public enum Scale: String, Codable { case european, us }

    public var index: Int
    public var scale: Scale
    public var pm25: Double?
    public var pm10: Double?

    public var category: String {
        switch scale {
        case .european:
            switch index {
            case ..<20: return "Good"
            case ..<40: return "Fair"
            case ..<60: return "Moderate"
            case ..<80: return "Poor"
            case ..<100: return "Very Poor"
            default: return "Extremely Poor"
            }
        case .us:
            switch index {
            case ...50: return "Good"
            case ...100: return "Moderate"
            case ...150: return "Unhealthy for Sensitive Groups"
            case ...200: return "Unhealthy"
            case ...300: return "Very Unhealthy"
            default: return "Hazardous"
            }
        }
    }

    /// Where the index sits on its scale's bar, 0…1.
    public var fraction: Double {
        let top: Double = scale == .european ? 120 : 400
        return min(max(Double(index) / top, 0), 1)
    }

    public var scaleName: String { scale == .european ? "European AQI" : "US AQI" }
}

extension HourForecast {
    /// The condition's symbol, drawn as heavy as this hour's amount.
    public var symbol: String {
        WeatherCondition(code: code).symbol(isDay: isDay, intensity: .hourly(precipitation))
    }
}

extension DayForecast {
    /// Open-Meteo marks a polar day with sunrise at midnight and sunset at
    /// the next midnight, and a polar night with both at midnight. Neither
    /// is a real sunrise or sunset (QA 2026-11-17: McMurdo's hourly strip
    /// showed "00:00 Sunset" next to "00:00 Sunrise").
    public var polarSun: PolarSun? {
        guard let sunrise, let sunset, abs(sunrise.timeIntervalSince(date)) < 60 else { return nil }
        let length = sunset.timeIntervalSince(sunrise)
        if abs(length) < 60 { return .neverUp }
        // 23 to 25 hours: a day that changes the clocks is still a whole day.
        if length >= 82_800 { return .alwaysUp }
        return nil
    }

    /// The sunrise that happens this day; nil on a polar day or night.
    public var actualSunrise: Date? { polarSun == nil ? sunrise : nil }
    /// The sunset that happens this day; nil on a polar day or night.
    public var actualSunset: Date? { polarSun == nil ? sunset : nil }

    /// The condition's symbol, drawn as heavy as the day's total.
    public var symbol: String {
        WeatherCondition(code: code).symbol(isDay: true, intensity: .daily(precipitationSum))
    }
}
