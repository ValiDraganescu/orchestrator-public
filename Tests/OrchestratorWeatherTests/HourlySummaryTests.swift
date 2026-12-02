import Foundation
import XCTest
@testable import OrchestratorWeather

/// QA 2026-11-17: at 12:08 in Bucharest the hourly card said "Light rain
/// expected around 11:00", meaning 11:00 the next day.
final class HourlySummaryTests: XCTestCase {
    private let bucharest = TimeZone(identifier: "Europe/Bucharest")!

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = bucharest
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// The clock as the Mac's locale writes it (21:00 or 9:00 PM).
    private func clock(_ date: Date) -> String { WeatherFormat.time(date, in: bucharest) }

    func testAnHourLaterTodayHasNoDay() {
        XCTAssertEqual(HourlyForecastCard.around(date(17, 21), now: date(17, 12, 8), in: bucharest), "around \(clock(date(17, 21)))")
    }

    func testAnHourOnTheNextDaySaysTomorrow() {
        XCTAssertEqual(HourlyForecastCard.around(date(18, 11), now: date(17, 12, 8), in: bucharest), "tomorrow around \(clock(date(18, 11)))")
        // The place's day counts, not the Mac's: 00:30 in Bucharest is already the 18th.
        XCTAssertEqual(HourlyForecastCard.around(date(18, 0, 30), now: date(17, 23, 50), in: bucharest), "tomorrow around \(clock(date(18, 0, 30)))")
    }
}
