import Foundation

/// Open-Meteo (open-meteo.com): forecast, air quality and city search.
/// Free, no API key, CC BY 4.0 (the page footer credits it). Everything
/// is requested in metric units; `WeatherUnits` converts for display.
public enum WeatherClient {
    public enum Failure: LocalizedError {
        case badResponse(Int)
        public var errorDescription: String? {
            switch self {
            case .badResponse(let code): return "The weather service answered \(code)."
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public static func forecast(latitude: Double, longitude: Double) async throws -> WeatherForecast {
        async let main = fetchForecast(latitude: latitude, longitude: longitude)
        async let air = try? fetchAirQuality(latitude: latitude, longitude: longitude)
        var forecast = try await main
        if let air = await air {
            let european = forecast.timeZoneID.hasPrefix("Europe/")
            if let index = european ? air.european_aqi : air.us_aqi {
                forecast.airQuality = AirQuality(index: Int(index.rounded()),
                                                 scale: european ? .european : .us,
                                                 pm25: air.pm2_5, pm10: air.pm10)
            }
        }
        return forecast
    }

    public static func search(_ query: String) async throws -> [WeatherPlace] {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let response: GeoResponse = try await get("https://geocoding-api.open-meteo.com/v1/search", [
            "name": query, "count": "20", "language": language, "format": "json",
        ])
        return (response.results ?? []).map { result in
            let detail = [result.admin1, result.country].compactMap { $0 }.filter { !$0.isEmpty && $0 != result.name }
            return WeatherPlace(id: "om-\(result.id)", name: result.name,
                                detail: detail.isEmpty ? nil : detail.joined(separator: ", "),
                                latitude: result.latitude, longitude: result.longitude)
        }
    }

    /// The usual high, low and rain for every day of the year at a spot
    /// (30 years of daily history; ~280 KB, fetched twice a year).
    public static func normals(latitude: Double, longitude: Double) async throws -> ClimateNormals {
        let response: ArchiveResponse = try await get("https://archive-api.open-meteo.com/v1/archive", [
            "latitude": String(latitude), "longitude": String(longitude),
            "start_date": "1996-01-01", "end_date": "2025-12-31",
            "daily": "temperature_2m_max,temperature_2m_min,precipitation_sum",
            "timezone": "auto", "timeformat": "unixtime",
        ])
        let d = response.daily
        return ClimateNormals.build(latitude: latitude, longitude: longitude,
                                    dates: d.time.map(Date.init(timeIntervalSince1970:)),
                                    highs: d.temperature_2m_max, lows: d.temperature_2m_min,
                                    precipitation: d.precipitation_sum,
                                    zone: TimeZone(identifier: response.timezone) ?? .current)
    }

    // MARK: - Requests

    private static func fetchForecast(latitude: Double, longitude: Double) async throws -> WeatherForecast {
        let response: ForecastResponse = try await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": String(latitude), "longitude": String(longitude),
            "timezone": "auto", "timeformat": "unixtime",
            "past_days": "1", "forecast_days": "10",
            "current": "temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,wind_gusts_10m,visibility,uv_index,dew_point_2m",
            "hourly": "temperature_2m,weather_code,is_day,precipitation_probability,precipitation,uv_index,pressure_msl,apparent_temperature,relative_humidity_2m,dew_point_2m,wind_speed_10m,wind_gusts_10m,wind_direction_10m,visibility",
            "minutely_15": "precipitation", "forecast_minutely_15": "12", "past_minutely_15": "1",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max,precipitation_sum,precipitation_probability_max",
        ])
        return response.forecast()
    }

    private static func fetchAirQuality(latitude: Double, longitude: Double) async throws -> AirCurrent {
        let response: AirResponse = try await get("https://air-quality-api.open-meteo.com/v1/air-quality", [
            "latitude": String(latitude), "longitude": String(longitude),
            "current": "european_aqi,us_aqi,pm2_5,pm10",
        ])
        return response.current
    }

    private static func get<T: Decodable>(_ base: String, _ query: [String: String]) async throws -> T {
        var components = URLComponents(string: base)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await session.data(from: components.url!)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.badResponse(http.statusCode)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Wire shapes (Open-Meteo's snake_case names, kept verbatim)

private struct ForecastResponse: Decodable {
    public let timezone: String
    public let current: Current
    public let hourly: Hourly
    public let daily: Daily
    public let minutely_15: Minutely?

    public struct Minutely: Decodable {
        public let time: [TimeInterval]
        public let precipitation: [Double?]
    }

    public struct Current: Decodable {
        public let time: TimeInterval
        public let temperature_2m: Double?
        public let relative_humidity_2m: Double?
        public let apparent_temperature: Double?
        public let is_day: Int?
        public let precipitation: Double?
        public let weather_code: Int?
        public let cloud_cover: Double?
        public let pressure_msl: Double?
        public let wind_speed_10m: Double?
        public let wind_direction_10m: Double?
        public let wind_gusts_10m: Double?
        public let visibility: Double?
        public let uv_index: Double?
        public let dew_point_2m: Double?
    }

    public struct Hourly: Decodable {
        public let time: [TimeInterval]
        public let temperature_2m: [Double?]
        public let weather_code: [Int?]
        public let is_day: [Int?]
        public let precipitation_probability: [Double?]
        public let precipitation: [Double?]
        public let uv_index: [Double?]
        public let pressure_msl: [Double?]
        public let apparent_temperature: [Double?]?
        public let relative_humidity_2m: [Double?]?
        public let dew_point_2m: [Double?]?
        public let wind_speed_10m: [Double?]?
        public let wind_gusts_10m: [Double?]?
        public let wind_direction_10m: [Double?]?
        public let visibility: [Double?]?
    }

    public struct Daily: Decodable {
        public let time: [TimeInterval]
        public let weather_code: [Int?]
        public let temperature_2m_max: [Double?]
        public let temperature_2m_min: [Double?]
        public let sunrise: [TimeInterval?]
        public let sunset: [TimeInterval?]
        public let uv_index_max: [Double?]
        public let precipitation_sum: [Double?]
        public let precipitation_probability_max: [Double?]
    }

    public func forecast() -> WeatherForecast {
        let c = current
        let temperature = c.temperature_2m ?? 0
        let conditions = CurrentConditions(
            time: Date(timeIntervalSince1970: c.time),
            temperature: temperature,
            apparentTemperature: c.apparent_temperature ?? temperature,
            humidity: c.relative_humidity_2m ?? 0,
            dewPoint: c.dew_point_2m ?? temperature,
            precipitation: c.precipitation ?? 0,
            pressure: c.pressure_msl ?? 1013,
            windSpeed: c.wind_speed_10m ?? 0,
            windDirection: c.wind_direction_10m ?? 0,
            windGusts: c.wind_gusts_10m ?? c.wind_speed_10m ?? 0,
            visibility: c.visibility ?? 10_000,
            uvIndex: c.uv_index ?? 0,
            cloudCover: c.cloud_cover ?? 0,
            code: c.weather_code ?? 0,
            isDay: (c.is_day ?? 1) == 1)

        let h = hourly
        let hours: [HourForecast] = h.time.indices.compactMap { i in
            guard let temp = h.temperature_2m[safe: i] ?? nil else { return nil }
            return HourForecast(
                time: Date(timeIntervalSince1970: h.time[i]),
                temperature: temp,
                code: (h.weather_code[safe: i] ?? nil) ?? 0,
                isDay: ((h.is_day[safe: i] ?? nil) ?? 1) == 1,
                precipitationProbability: h.precipitation_probability[safe: i] ?? nil,
                precipitation: (h.precipitation[safe: i] ?? nil) ?? 0,
                uvIndex: (h.uv_index[safe: i] ?? nil) ?? 0,
                pressure: h.pressure_msl[safe: i] ?? nil,
                apparentTemperature: h.apparent_temperature?[safe: i] ?? nil,
                humidity: h.relative_humidity_2m?[safe: i] ?? nil,
                dewPoint: h.dew_point_2m?[safe: i] ?? nil,
                windSpeed: h.wind_speed_10m?[safe: i] ?? nil,
                windGusts: h.wind_gusts_10m?[safe: i] ?? nil,
                windDirection: h.wind_direction_10m?[safe: i] ?? nil,
                visibility: h.visibility?[safe: i] ?? nil)
        }

        let d = daily
        let days: [DayForecast] = d.time.indices.compactMap { i in
            guard let high = d.temperature_2m_max[safe: i] ?? nil,
                  let low = d.temperature_2m_min[safe: i] ?? nil else { return nil }
            return DayForecast(
                date: Date(timeIntervalSince1970: d.time[i]),
                code: (d.weather_code[safe: i] ?? nil) ?? 0,
                high: high, low: low,
                sunrise: (d.sunrise[safe: i] ?? nil).map(Date.init(timeIntervalSince1970:)),
                sunset: (d.sunset[safe: i] ?? nil).map(Date.init(timeIntervalSince1970:)),
                uvMax: (d.uv_index_max[safe: i] ?? nil) ?? 0,
                precipitationSum: (d.precipitation_sum[safe: i] ?? nil) ?? 0,
                precipitationProbability: d.precipitation_probability_max[safe: i] ?? nil)
        }

        let minutes = minutely_15.map { m in
            m.time.indices.map { i in
                MinuteForecast(time: Date(timeIntervalSince1970: m.time[i]),
                               precipitation: (m.precipitation[safe: i] ?? nil) ?? 0)
            }
        }

        return WeatherForecast(fetchedAt: Date(), timeZoneID: timezone, current: conditions,
                               hourly: hours, daily: days, airQuality: nil, minutely: minutes)
    }
}

private struct ArchiveResponse: Decodable {
    public let timezone: String
    public let daily: Daily

    public struct Daily: Decodable {
        public let time: [TimeInterval]
        public let temperature_2m_max: [Double?]
        public let temperature_2m_min: [Double?]
        public let precipitation_sum: [Double?]
    }
}

private struct AirResponse: Decodable {
    public let current: AirCurrent
}

private struct AirCurrent: Decodable {
    public let european_aqi: Double?
    public let us_aqi: Double?
    public let pm2_5: Double?
    public let pm10: Double?
}

private struct GeoResponse: Decodable {
    public let results: [Result]?

    public struct Result: Decodable {
        public let id: Int
        public let name: String
        public let latitude: Double
        public let longitude: Double
        public let country: String?
        public let admin1: String?
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
