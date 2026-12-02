import CoreLocation
import Foundation
import OrchestratorWeather
import XCTest

/// Made-up weather for the Weather tab's render check, written where a
/// real `WeatherStore` reads it (its own defaults suite and cache folder),
/// so the tab's real loading path runs and nothing is fetched.
@MainActor
enum WeatherTabFixture {
    struct Spot {
        let id: String
        let name: String
        let detail: String?
        let latitude: Double
        let longitude: Double
        let zone: String
        /// Open-Meteo weather code now, and the day's low / high (°C).
        let code: Int
        let low: Double
        let high: Double
        var wetNextHour = false
        var aqi = 22
        var usAQI = false
    }

    static let bucharest = Spot(id: WeatherPlace.currentID, name: "Bucharest", detail: nil, latitude: 44.4268, longitude: 26.1025,
                                zone: "Europe/Bucharest", code: 61, low: 5, high: 10, wetNextHour: true)
    static let saved: [Spot] = [
        Spot(id: "cluj", name: "Cluj-Napoca", detail: "Cluj, Romania", latitude: 46.7712, longitude: 23.6236,
             zone: "Europe/Bucharest", code: 3, low: 2, high: 7),
        Spot(id: "brasov", name: "Brașov", detail: "Brașov, Romania", latitude: 45.6427, longitude: 25.5887,
             zone: "Europe/Bucharest", code: 45, low: -1, high: 5),
        Spot(id: "constanta", name: "Constanța", detail: "Constanța, Romania", latitude: 44.1598, longitude: 28.6348,
             zone: "Europe/Bucharest", code: 2, low: 9, high: 13),
        Spot(id: "vienna", name: "Vienna", detail: "Vienna, Austria", latitude: 48.2082, longitude: 16.3738,
             zone: "Europe/Vienna", code: 1, low: 1, high: 9),
        Spot(id: "sfantu", name: "Sfântu Gheorghe, Covasna", detail: "Covasna, Romania", latitude: 45.8636, longitude: 25.7875,
             zone: "Europe/Bucharest", code: 3, low: -2, high: 5),
        Spot(id: "denver", name: "Denver", detail: "Colorado, United States", latitude: 39.7392, longitude: -104.9903,
             zone: "America/Denver", code: 0, low: -4, high: 12, aqi: 41, usAQI: true),
    ]
    static let salzburg = Spot(id: "salzburg", name: "Salzburg", detail: "Salzburg, Austria", latitude: 47.8095, longitude: 13.055,
                               zone: "Europe/Vienna", code: 2, low: 0, high: 8, aqi: 18)

    static func place(_ spot: Spot) -> WeatherPlace {
        WeatherPlace(id: spot.id, name: spot.name, detail: spot.detail, latitude: spot.latitude, longitude: spot.longitude)
    }

    /// A store over a fresh defaults suite and cache folder. `seeded`: My
    /// Location (Bucharest, with a red and a yellow warning, wet next hour)
    /// and six saved places; otherwise none, with location access refused.
    static func store(seeded: Bool, scratch: URL) throws -> (WeatherStore, UserDefaults) {
        let suite = "orc-weather-render-\(UUID().uuidString.prefix(8))"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = scratch.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults.set(false, forKey: "WeatherFahrenheit")
        guard seeded else {
            return (WeatherStore(defaults: defaults, directory: folder, locate: { .denied }, fetches: false), defaults)
        }
        let encoder = JSONEncoder()
        defaults.set(try encoder.encode(saved.map(place)), forKey: "WeatherPlaces")
        defaults.set(try encoder.encode(place(bucharest)), forKey: "WeatherCurrentPlace")
        defaults.set(WeatherPlace.currentID, forKey: "WeatherSelectedPlace")
        var forecasts: [String: Any] = [:]
        var normals: [String: Any] = [:]
        for spot in [bucharest] + saved {
            forecasts[spot.id] = forecast(spot)
            normals[spot.id] = normal(spot)
        }
        try JSONSerialization.data(withJSONObject: forecasts).write(to: folder.appendingPathComponent("weather-cache.json"))
        try JSONSerialization.data(withJSONObject: normals).write(to: folder.appendingPathComponent("weather-normals.json"))
        try JSONSerialization.data(withJSONObject: [WeatherPlace.currentID: alerts()]).write(to: folder.appendingPathComponent("weather-alerts.json"))
        let here = CLLocation(latitude: bucharest.latitude, longitude: bucharest.longitude)
        return (WeatherStore(defaults: defaults, directory: folder, locate: { .located(here) }, fetches: false), defaults)
    }

    /// A searched place's forecast, decoded the way the cache is.
    static func decodedForecast(_ spot: Spot) throws -> WeatherForecast {
        try JSONDecoder().decode(WeatherForecast.self, from: JSONSerialization.data(withJSONObject: forecast(spot)))
    }

    /// Ten minutes of radar frames from a host that refuses at once (no tile leaves the machine).
    nonisolated static var mapTimeline: WeatherMapTimeline {
        let now = Date()
        let frames = (0..<13).map { step in
            WeatherMapFrame(date: now.addingTimeInterval(Double(step - 12) * 600),
                            source: .radar(path: "/v2/radar/fixture\(step)", host: "http://127.0.0.1:9"))
        }
        return WeatherMapTimeline(frames: frames, nowIndex: frames.count - 1)
    }

    // MARK: - The JSON, as `WeatherForecast` encodes it (dates as seconds since 2001)

    private static func stamp(_ date: Date) -> Double { date.timeIntervalSinceReferenceDate }

    private static func forecast(_ spot: Spot) -> [String: Any] {
        let zone = TimeZone(identifier: spot.zone)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = Date()
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
        let wet = [51, 53, 55, 61, 63, 65, 80, 81].contains(spot.code)
        var hourly: [[String: Any]] = []
        for hour in 0..<(12 * 24) {
            let time = yesterday.addingTimeInterval(Double(hour) * 3600)
            let local = calendar.component(.hour, from: time)
            let isDay = (7..<17).contains(local)
            // Coldest at 05:00, warmest at 14:00.
            let swing = (1 - cos(Double((local + 19) % 24) / 24 * 2 * .pi)) / 2
            let day = Double(hour / 24)
            let temperature = spot.low + (spot.high - spot.low) * swing + sin(day) * 1.5
            let raining = wet && time < now.addingTimeInterval(3 * 3600) && time > now.addingTimeInterval(-6 * 3600)
            hourly.append([
                "time": stamp(time), "temperature": temperature, "code": raining ? spot.code : (wet ? 3 : spot.code),
                "isDay": isDay, "precipitationProbability": raining ? 90 : 20, "precipitation": raining ? 0.7 : 0,
                "uvIndex": isDay ? 2.0 : 0, "pressure": 1012 + sin(Double(hour) / 9) * 6,
                "apparentTemperature": temperature - 2.5, "humidity": 78, "dewPoint": temperature - 3,
                "windSpeed": 14 + sin(Double(hour) / 5) * 6, "windGusts": 38, "windDirection": 250, "visibility": spot.code == 45 ? 400 : 18_000,
            ])
        }
        var daily: [[String: Any]] = []
        for index in 0..<12 {
            let date = calendar.date(byAdding: .day, value: index, to: yesterday)!
            daily.append([
                "date": stamp(date), "code": index == 1 ? spot.code : [3, 2, 61, 1, 0, 45, 71][index % 7],
                "high": spot.high + sin(Double(index)) * 3, "low": spot.low + sin(Double(index)) * 2,
                "sunrise": stamp(date.addingTimeInterval(7 * 3600 + 12 * 60)), "sunset": stamp(date.addingTimeInterval(16 * 3600 + 47 * 60)),
                "uvMax": 2.0, "precipitationSum": index == 1 && wet ? 4.2 : Double(index % 3), "precipitationProbability": index == 1 && wet ? 90 : 20,
            ])
        }
        let currentHour = hourly.last { ($0["time"] as! Double) <= stamp(now) } ?? hourly[0]
        let current: [String: Any] = [
            "time": stamp(now), "temperature": currentHour["temperature"]!, "apparentTemperature": (currentHour["temperature"] as! Double) - 2.5,
            "humidity": 78, "dewPoint": (currentHour["temperature"] as! Double) - 3, "precipitation": wet ? 0.4 : 0,
            "pressure": 1012, "windSpeed": 17, "windDirection": 250, "windGusts": 54, "visibility": spot.code == 45 ? 400 : 18_000,
            "uvIndex": 1.0, "cloudCover": wet || spot.code == 3 ? 95 : 20, "code": spot.code, "isDay": currentHour["isDay"]!,
        ]
        var forecast: [String: Any] = [
            "fetchedAt": stamp(now), "timeZoneID": spot.zone, "current": current, "hourly": hourly, "daily": daily,
            "airQuality": ["index": spot.aqi, "scale": spot.usAQI ? "us" : "european", "pm25": 9, "pm10": 14],
        ]
        if spot.wetNextHour {
            let start = calendar.dateInterval(of: .hour, for: now)!.start
            forecast["minutely"] = (0..<16).map { step -> [String: Any] in
                ["time": stamp(start.addingTimeInterval(Double(step) * 900)), "precipitation": step < 7 ? 0.3 - Double(step) * 0.04 : 0]
            }
        }
        return forecast
    }

    private static func normal(_ spot: Spot) -> [String: Any] {
        [
            "latitude": spot.latitude, "longitude": spot.longitude, "fetchedAt": stamp(Date()),
            "days": (0..<366).map { _ in ["high": spot.high + 1, "low": spot.low - 2, "precipitation": 1.4] },
        ]
    }

    private static func alerts() -> [[String: Any]] {
        let now = Date()
        return [
            ["id": "red-wind", "event": "Wind", "level": 4, "headline": "Red wind warning",
             "description": "Gusts of 90 to 110 km/h.", "onset": stamp(now.addingTimeInterval(4 * 3600)),
             "expires": stamp(now.addingTimeInterval(20 * 3600)), "sender": "Administrația Națională de Meteorologie"],
            ["id": "yellow-rain", "event": "Rain", "level": 2, "headline": "Yellow rain warning",
             "description": "20 to 25 l/m² in 6 hours.", "onset": stamp(now.addingTimeInterval(-2 * 3600)),
             "expires": stamp(now.addingTimeInterval(3 * 3600)), "sender": "Administrația Națională de Meteorologie"],
        ]
    }
}
