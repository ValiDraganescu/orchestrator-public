import Foundation
import XCTest
@testable import OrchestratorWeather

/// D15: the Precipitation map card's sentence and the Hourly card's come
/// from one rule on the same hours. QA 2026-11-17 saw the map card say "No
/// precipitation expected" beside an hourly "Rain expected": the map card
/// took any hour with a 50% chance, the hourly card a rain code at 40%.
final class PrecipitationAgreementTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Bucharest")!
    private var noon: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12))!
    }

    /// Cloudy now; `wet` maps an hour offset to (code, chance).
    private func forecast(now code: Int = 3, _ wet: [Int: (Int, Double)]) -> WeatherForecast {
        let hours = (0..<30).map { offset -> HourForecast in
            let (hourCode, chance) = wet[offset] ?? (3, 10)
            return HourForecast(time: noon.addingTimeInterval(Double(offset) * 3600), temperature: 8, code: hourCode, isDay: true,
                                precipitationProbability: chance, precipitation: 0, uvIndex: 1, pressure: nil)
        }
        let current = CurrentConditions(time: noon, temperature: 8, apparentTemperature: 6, humidity: 80, dewPoint: 4,
                                        precipitation: 0, pressure: 1015, windSpeed: 10, windDirection: 180, windGusts: 15,
                                        visibility: 10_000, uvIndex: 1, cloudCover: 100, code: code, isDay: true)
        return WeatherForecast(fetchedAt: noon, timeZoneID: zone.identifier, current: current, hourly: hours, daily: [])
    }

    private func clock(_ hoursFromNoon: Int) -> String {
        WeatherFormat.time(noon.addingTimeInterval(Double(hoursFromNoon) * 3600), in: zone)
    }

    private let units = WeatherUnits(fahrenheit: false)

    func testRainAtAFortyFivePercentChanceIsInBothCards() {
        // Light rain (61) at 15:00 with 45%: the map card used to say none.
        let wet = forecast([3: (61, 45)])
        XCTAssertEqual(HourlyForecastCard.summary(wet, units: units, now: noon), "Light rain expected around \(clock(3)).")
        XCTAssertEqual(PrecipitationMapCard.summary(wet, now: noon), "Precipitation likely around \(clock(3)).")
    }

    func testAHighChanceOnADryCodeIsInNeither() {
        // Cloudy hours at 60%: the map card used to say "likely in the next hour".
        let cloudy = forecast([1: (3, 60), 2: (3, 60)])
        XCTAssertEqual(HourlyForecastCard.summary(cloudy, units: units, now: noon), "Cloudy conditions will continue for the rest of the day.")
        XCTAssertEqual(PrecipitationMapCard.summary(cloudy, now: noon), "No precipitation expected in the next 24 hours.")
    }

    func testRainNowEndsAtTheSameHourInBoth() {
        let raining = forecast(now: 63, [0: (63, 90), 1: (63, 90), 2: (61, 70)])
        XCTAssertEqual(HourlyForecastCard.summary(raining, units: units, now: noon), "Rain expected to end around \(clock(3)).")
        XCTAssertEqual(PrecipitationMapCard.summary(raining, now: noon), "Precipitation expected to end around \(clock(3)).")
    }

    func testRainWithinTheHourIsTheNextHour() {
        let soon = forecast([1: (61, 80)])
        XCTAssertEqual(PrecipitationMapCard.summary(soon, now: noon.addingTimeInterval(10 * 60)), "Precipitation likely in the next hour.")
    }
}
