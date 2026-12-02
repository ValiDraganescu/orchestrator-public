import Foundation

/// Display units. Data arrives metric (°C, km/h, mm, m, hPa); the
/// temperature unit is the user's choice, the rest follow the region
/// (US → mph, in, mi, inHg).
public struct WeatherUnits: Equatable {
    public var fahrenheit: Bool
    public var imperial: Bool = Locale.current.measurementSystem == .us

    public func degrees(_ celsius: Double) -> Double {
        fahrenheit ? celsius * 9 / 5 + 32 : celsius
    }

    public func temperature(_ celsius: Double) -> String {
        "\(Int(degrees(celsius).rounded()))°"
    }

    public func windSpeed(_ kmh: Double) -> String {
        "\(Int((imperial ? kmh * 0.621371 : kmh).rounded()))"
    }

    public var windUnit: String { imperial ? "mph" : "km/h" }

    public func wind(_ kmh: Double) -> String { "\(windSpeed(kmh)) \(windUnit)" }

    public func precipitation(_ mm: Double) -> String {
        if imperial {
            let inches = mm / 25.4
            return inches > 0 && inches < 0.01 ? "<0.01″" : String(format: "%.2f″", inches)
        }
        if mm > 0 && mm < 0.5 { return "<1 mm" }
        return "\(Int(mm.rounded())) mm"
    }

    /// A small amount for one hour: "0.4 mm", "3 mm", "0.02″".
    public func precipitationAmount(_ mm: Double) -> String {
        if imperial { return String(format: "%.2f″", mm / 25.4) }
        return mm < 10 ? String(format: "%.1f mm", mm) : "\(Int(mm.rounded())) mm"
    }

    public func visibility(_ metres: Double) -> String {
        let value = imperial ? metres / 1609.34 : metres / 1000
        let unit = imperial ? "mi" : "km"
        return value >= 10 ? "\(Int(value.rounded())) \(unit)" : String(format: "%.1f %@", value, unit)
    }

    public func pressureValue(_ hPa: Double) -> String {
        imperial ? String(format: "%.2f", hPa * 0.02953) : "\(Int(hPa.rounded()))"
    }

    public var pressureUnit: String { imperial ? "inHg" : "hPa" }
}

/// Times and days in the place's own time zone.
public enum WeatherFormat {
    public static func hour(_ date: Date, in zone: TimeZone) -> String {
        formatter("j", zone).string(from: date)
    }

    public static func time(_ date: Date, in zone: TimeZone) -> String {
        formatter("jmm", zone).string(from: date)
    }

    public static func weekday(_ date: Date, in zone: TimeZone) -> String {
        formatter("EEE", zone).string(from: date)
    }

    /// "04.11": day and month, always in that order.
    public static func dayMonth(_ date: Date, in zone: TimeZone) -> String {
        formatter("dd.MM", zone, fixed: true).string(from: date)
    }

    private static var cache: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    private static func formatter(_ template: String, _ zone: TimeZone, fixed: Bool = false) -> DateFormatter {
        let key = "\(fixed ? "=" : "")\(template)|\(zone.identifier)"
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        let formatter = DateFormatter()
        formatter.timeZone = zone
        if fixed { formatter.dateFormat = template } else { formatter.setLocalizedDateFormatFromTemplate(template) }
        cache[key] = formatter
        return formatter
    }

    /// Compass point for a bearing in degrees.
    public static func compassPoint(_ degrees: Double) -> String {
        let points = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                      "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        let index = Int(((degrees.truncatingRemainder(dividingBy: 360) + 360) / 22.5).rounded()) % 16
        return points[index]
    }
}
