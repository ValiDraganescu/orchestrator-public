import Foundation

/// What's usual for a place on a day of the year: the 1996–2025 mean of
/// the daily high, low and precipitation, from Open-Meteo's historical
/// archive (ERA5), smoothed over a fortnight around each date.
public struct ClimateNormals: Codable {
    public struct Day: Codable {
        public var high: Double
        public var low: Double
        /// mm per day.
        public var precipitation: Double
    }

    public var latitude: Double
    public var longitude: Double
    public var fetchedAt: Date
    /// Index 0 is 1 January … 365 is 31 December of a leap year.
    public var days: [Day]

    public func normal(on date: Date, in zone: TimeZone) -> Day? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let index = Self.dayIndex(date, calendar), days.indices.contains(index) else { return nil }
        return days[index]
    }

    /// Still good for a place at this spot? (Normals change slowly; refetch
    /// twice a year, or when My Location moves more than ~30 km.)
    public func fits(latitude: Double, longitude: Double) -> Bool {
        abs(self.latitude - latitude) < 0.3 && abs(self.longitude - longitude) < 0.3
            && Date().timeIntervalSince(fetchedAt) < 180 * 86_400
    }

    /// Day of a leap year (0…365), so 29 February has its own slot.
    public static func dayIndex(_ date: Date, _ calendar: Calendar) -> Int? {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        let before = [0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335]
        return before[month - 1] + day - 1
    }

    /// Averages each calendar slot over the years, then over ±7 days.
    public static func build(latitude: Double, longitude: Double, dates: [Date], highs: [Double?], lows: [Double?],
                      precipitation: [Double?], zone: TimeZone) -> ClimateNormals {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var sums = [(high: Double, low: Double, rain: Double, count: Double)](repeating: (0, 0, 0, 0), count: 366)
        for (i, date) in dates.enumerated() {
            guard let index = dayIndex(date, calendar),
                  let high = highs[safeIndex: i] ?? nil, let low = lows[safeIndex: i] ?? nil else { continue }
            sums[index].high += high
            sums[index].low += low
            sums[index].rain += (precipitation[safeIndex: i] ?? nil) ?? 0
            sums[index].count += 1
        }
        let days: [Day] = (0..<366).map { index in
            var high = 0.0, low = 0.0, rain = 0.0, count = 0.0
            for offset in -7...7 {
                let slot = sums[(index + offset + 366) % 366]
                high += slot.high; low += slot.low; rain += slot.rain; count += slot.count
            }
            guard count > 0 else { return Day(high: 0, low: 0, precipitation: 0) }
            return Day(high: high / count, low: low / count, precipitation: rain / count)
        }
        return ClimateNormals(latitude: latitude, longitude: longitude, fetchedAt: Date(), days: days)
    }
}

private extension Array {
    subscript(safeIndex index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
