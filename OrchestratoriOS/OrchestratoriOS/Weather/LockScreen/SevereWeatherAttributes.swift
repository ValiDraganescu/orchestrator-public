import ActivityKit
import SwiftUI

/// The red-warning Live Activity's data (app ↔ widget extension). Kept
/// well under ActivityKit's 4 KB: text is pre-formatted in the user's
/// units, the series is at most 12 hourly values.
struct SevereWeatherAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var hazard: SevereHazard
        /// "Wind", "Rain-Flood", "Tornado"…
        var event: String
        var headline: String?
        var onset: Date?
        var expires: Date?
        /// "Gusts up to 95 km/h"
        var metric: String?
        /// "95 km/h", for the Dynamic Island.
        var metricShort: String?
        /// Hourly values of the hazard's series from `seriesStart`.
        var series: [Double]
        var seriesStart: Date?
        /// "Gusts", "Rain", "Temperature", "Visibility"
        var seriesLabel: String?
        /// The current temperature and condition symbol at the place.
        var temperature: String?
        var symbol: String?
        /// The Lock Screen wallpaper's bottom colour, so the activity sits
        /// in it rather than on it.
        var stage: [Double]
        var timeZoneID: String

        var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }

        var stageColor: Color {
            stage.count == 3 ? Color(red: stage[0], green: stage[1], blue: stage[2])
                : Color(red: 0.08, green: 0.06, blue: 0.08)
        }

        /// "Red Wind Warning".
        var title: String { "Red \(event) Warning" }

        func hasStarted(at now: Date) -> Bool { (onset ?? .distantPast) <= now }
    }

    var placeName: String
    var placeID: String
    var alertID: String
}

/// The red of a red warning, everywhere it's shown.
extension Color {
    static let severeRed = Color(red: 1.0, green: 0.27, blue: 0.23)
}
