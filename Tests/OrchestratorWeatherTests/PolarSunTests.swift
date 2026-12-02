import Foundation
import XCTest
@testable import OrchestratorWeather

/// A polar place's day as Open-Meteo sends it (captured 2026-11-17): the
/// QA pass found McMurdo's hourly strip showing "00:00 Sunset" beside
/// "00:00 Sunrise", and its painting turning to dusk before midnight.
final class PolarSunTests: XCTestCase {
    private func day(_ start: TimeInterval, sunrise: TimeInterval?, sunset: TimeInterval?) -> DayForecast {
        DayForecast(date: Date(timeIntervalSince1970: start), code: 3, high: -2, low: -13,
                    sunrise: sunrise.map(Date.init(timeIntervalSince1970:)),
                    sunset: sunset.map(Date.init(timeIntervalSince1970:)),
                    uvMax: 1, precipitationSum: 0, precipitationProbability: nil)
    }

    func testMidnightSunAtMcMurdo() {
        // Antarctica/McMurdo, 17 Nov: sunrise at midnight, sunset at the next midnight.
        let mcmurdo = day(1_794_826_800, sunrise: 1_794_826_800, sunset: 1_794_913_200)
        XCTAssertEqual(mcmurdo.polarSun, .alwaysUp)
        XCTAssertNil(mcmurdo.actualSunrise)
        XCTAssertNil(mcmurdo.actualSunset)
    }

    func testPolarNightAtLongyearbyen() {
        // Arctic/Longyearbyen, 17 Nov: sunrise and sunset both at midnight.
        let longyearbyen = day(1_794_870_000, sunrise: 1_794_870_000, sunset: 1_794_870_000)
        XCTAssertEqual(longyearbyen.polarSun, .neverUp)
        XCTAssertNil(longyearbyen.actualSunrise)
    }

    func testAnOrdinaryDayKeepsItsSunriseAndSunset() {
        let start: TimeInterval = 1_794_866_400   // Bucharest, 17 Nov 00:00
        let bucharest = day(start, sunrise: start + 7 * 3600 + 18 * 60, sunset: start + 16 * 3600 + 49 * 60)
        XCTAssertNil(bucharest.polarSun)
        XCTAssertEqual(bucharest.actualSunrise, bucharest.sunrise)
        XCTAssertEqual(bucharest.actualSunset, bucharest.sunset)
        XCTAssertNil(day(start, sunrise: nil, sunset: nil).polarSun)
    }

    func testThePolarDayIsDayAllDayNotDuskBeforeMidnight() {
        let mcmurdo = day(1_794_826_800, sunrise: 1_794_826_800, sunset: 1_794_913_200)
        let late = Date(timeIntervalSince1970: 1_794_913_200 - 30 * 60)   // 23:30
        XCTAssertEqual(SceneContext.phase(at: late, sunrise: mcmurdo.actualSunrise, sunset: mcmurdo.actualSunset, isDay: true), .day)
    }
}
