import ActivityKit
import Foundation
import UIKit

/// Runs the red-warning Live Activity: one per red warning in force (or
/// starting within 6 hours) for any page, at most two. Updated whenever
/// warnings or forecasts are refreshed, ended when the warning is gone.
///
/// iOS only lets an app *start* a Live Activity from the foreground (or
/// from a Shortcut running a `LiveActivityIntent`, like the wallpaper
/// action), so a warning found in the background is started the next
/// time one of those runs, or when its notification is tapped. Each
/// warning starts once: swiping it away is respected, until "Show on Lock
/// Screen" asks again.
@MainActor
enum SevereWeatherLiveActivity {
    private static let startedKey = "WeatherLiveActivityStarted"

    struct Candidate {
        let place: WeatherPlace
        let alert: WeatherAlert
    }

    /// The red warnings that warrant an activity now, most urgent first.
    static func candidates(places: [WeatherPlace], alerts: [String: [WeatherAlert]], now: Date = Date()) -> [Candidate] {
        var seen = Set<String>()
        var list: [Candidate] = []
        for place in places {
            for alert in alerts[place.id] ?? [] where alert.level == .red && alert.isActive(at: now)
                && (alert.onset ?? now) <= now.addingTimeInterval(6 * 3600) && seen.insert(alert.id).inserted {
                list.append(Candidate(place: place, alert: alert))
            }
        }
        return Array(list.sorted { ($0.alert.onset ?? .distantPast) < ($1.alert.onset ?? .distantPast) }.prefix(2))
    }

    /// Bring the activities in line with the warnings. `alerts` defaults
    /// to the last saved ones; `mayStart` says whether new activities may
    /// be requested from here; `force` restarts that warning's activity
    /// even if it was swiped away.
    static func sync(alerts: [String: [WeatherAlert]]? = nil, mayStart: Bool, force: String? = nil) async {
        guard let snapshot = WeatherSnapshot.load() else { return }
        let units = WeatherUnits(fahrenheit: snapshot.fahrenheit)
        let wanted = candidates(places: snapshot.places, alerts: alerts ?? WeatherStore.savedAlerts())
        var started = UserDefaults.standard.stringArray(forKey: startedKey) ?? []

        for activity in Activity<SevereWeatherAttributes>.activities {
            let id = activity.attributes.alertID
            if id.hasPrefix("demo-") {
                // A preview ends two minutes in (its onset is an hour before it started),
                // even when the app was suspended when its own timer was due.
                if Date() > (activity.content.state.onset ?? .distantPast).addingTimeInterval(3600 + 120) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                continue
            }
            if let match = wanted.first(where: { $0.alert.id == id && $0.place.id == activity.attributes.placeID }) {
                await activity.update(content(for: match, snapshot: snapshot, units: units))
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let running = Set(Activity<SevereWeatherAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }.map(\.attributes.alertID))
        for candidate in wanted where !running.contains(candidate.alert.id) {
            let id = candidate.alert.id
            guard force == id || mayStart && !started.contains(id) else { continue }
            let attributes = SevereWeatherAttributes(placeName: candidate.place.name, placeID: candidate.place.id,
                                                     alertID: id)
            do {
                _ = try Activity.request(attributes: attributes,
                                         content: content(for: candidate, snapshot: snapshot, units: units))
                if !started.contains(id) { started.append(id) }
            } catch {
                // Not allowed from here (background); the next foreground pass starts it.
            }
        }
        UserDefaults.standard.set(Array(started.suffix(100)), forKey: startedKey)
    }

    private static func content(for candidate: Candidate, snapshot: WeatherSnapshot,
                                units: WeatherUnits) -> ActivityContent<SevereWeatherAttributes.ContentState> {
        let forecast = snapshot.forecasts[candidate.place.id]
        let state = SevereWeatherAttributes.ContentState.make(alert: candidate.alert, place: candidate.place,
                                                              forecast: forecast, units: units)
        return ActivityContent(state: state, staleDate: candidate.alert.expires, relevanceScore: 100)
    }

    // MARK: - Demo

    /// A sample red warning of one kind for the first page, to see the
    /// design; it ends itself after two minutes (or on the next sync).
    static func startDemo(_ hazard: SevereHazard) async {
        guard let snapshot = WeatherSnapshot.load(), let place = snapshot.places.first else { return }
        for activity in Activity<SevereWeatherAttributes>.activities where activity.attributes.alertID.hasPrefix("demo-") {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let now = Date()
        let alert = WeatherAlert(id: "demo-\(hazard.rawValue)", event: demoEvent(hazard), level: .red,
                                 headline: "Sample red warning, to preview the Lock Screen.",
                                 onset: now.addingTimeInterval(-3600), expires: now.addingTimeInterval(5 * 3600),
                                 sender: "Orchestrator")
        let units = WeatherUnits(fahrenheit: snapshot.fahrenheit)
        var state = SevereWeatherAttributes.ContentState.make(alert: alert, place: place,
                                                              forecast: snapshot.forecasts[place.id], units: units)
        if state.series.allSatisfy({ $0 == 0 }) { state.series = demoSeries }
        let attributes = SevereWeatherAttributes(placeName: place.name, placeID: place.id, alertID: alert.id)
        guard let activity = try? Activity.request(attributes: attributes,
                                                   content: ActivityContent(state: state, staleDate: now.addingTimeInterval(120)))
        else { return }
        Task {
            try? await Task.sleep(for: .seconds(120))
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static let demoSeries: [Double] = [2, 4, 7, 11, 14, 12, 9, 6, 4, 2]

    private static func demoEvent(_ hazard: SevereHazard) -> String {
        switch hazard {
        case .snow: "Snow/Ice"
        case .heat: "High Temperature"
        case .cold: "Low Temperature"
        case .fire: "Forest Fire"
        case .coastal: "Coastal Event"
        case .thunderstorm: "Thunderstorm"
        default: hazard.rawValue.capitalized
        }
    }
}

// MARK: - Content

extension SevereWeatherAttributes.ContentState {
    /// The activity's content for a warning: the hazard's own number and
    /// hourly series over the warning's next 12 hours, and the stage colour
    /// the wallpaper uses under it.
    static func make(alert: WeatherAlert, place: WeatherPlace, forecast: WeatherForecast?,
                     units: WeatherUnits, now: Date = Date()) -> Self {
        let hazard = SevereHazard(event: alert.event)
        let zone = forecast?.timeZone ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let from = max(now, alert.onset ?? now)
        let start = calendar.dateInterval(of: .hour, for: from)?.start ?? from
        let end = min(alert.expires ?? start.addingTimeInterval(12 * 3600), start.addingTimeInterval(12 * 3600))
        var hours = (forecast?.hourly ?? []).filter { $0.time >= start && $0.time < end }
        if hours.count < 4 {
            hours = Array((forecast?.hourly ?? []).filter { $0.time >= start }.prefix(6))
        }

        var series: [Double] = []
        var label: String?
        var metric: String?
        var short: String?
        let until = alert.expires.map { " by \(WeatherFormat.time($0, in: zone))" } ?? ""
        switch hazard.series {
        case .gusts:
            series = hours.map { $0.windGusts ?? $0.windSpeed ?? 0 }
            label = "Gusts"
            if let peak = series.max(), peak > 0 {
                metric = "Gusts up to \(units.wind(peak))"
                short = units.wind(peak)
            }
        case .precipitation:
            series = hours.map(\.precipitation)
            label = hazard == .snow ? "Snow" : "Rain"
            let total = series.reduce(0, +)
            if total >= 0.1 {
                if hazard == .snow {
                    // About 1 cm of snow per mm of water.
                    let amount = units.imperial ? String(format: "%.0f″", total / 2.54) : "\(Int(total.rounded())) cm"
                    metric = "About \(amount) of snow\(until)"
                    short = amount
                } else {
                    metric = "About \(units.precipitationAmount(total))\(until)"
                    short = units.precipitationAmount(total)
                }
            }
            if hazard == .thunderstorm, let gust = hours.compactMap(\.windGusts).max(), gust >= 40 {
                metric = [metric, "gusts \(units.wind(gust))"].compactMap { $0 }.joined(separator: ", ")
            }
        case .temperature:
            series = hours.map(\.temperature)
            label = "Temperature"
            if hazard == .heat, let peak = series.max() {
                metric = "Up to \(units.temperature(peak))"
                if let feels = hours.compactMap(\.apparentTemperature).max(), feels > peak + 1 {
                    metric! += ", feels like \(units.temperature(feels))"
                }
                short = units.temperature(peak)
            } else if let low = series.min() {
                metric = "Down to \(units.temperature(low))"
                if let feels = hours.compactMap(\.apparentTemperature).min(), feels < low - 1 {
                    metric! += ", feels like \(units.temperature(feels))"
                }
                short = units.temperature(low)
            }
        case .visibility:
            series = hours.map { $0.visibility ?? 10_000 }
            label = "Visibility"
            if let low = series.min() {
                metric = "Visibility down to \(units.visibility(low))"
                short = units.visibility(low)
            }
        case .none:
            break
        }

        let context = forecast.map { SceneContext(forecast: $0, latitude: place.latitude, now: now) }
        return .init(hazard: hazard,
                     event: alert.event,
                     headline: alert.headline.map { $0.count > 160 ? String($0.prefix(157)) + "…" : $0 },
                     onset: alert.onset,
                     expires: alert.expires,
                     metric: metric,
                     metricShort: short,
                     series: Array(series.prefix(12)),
                     seriesStart: hours.isEmpty ? nil : start,
                     seriesLabel: label,
                     temperature: forecast.map { units.temperature($0.current.temperature) },
                     symbol: forecast.map { $0.condition.symbol(isDay: $0.current.isDay) },
                     stage: LockScreenStage.wallpaperStage ?? LockScreenStage.rgb(context, severe: true),
                     timeZoneID: zone.identifier)
    }
}

// MARK: - Stage

/// The deep colour the wallpaper fades into at the bottom, where
/// notifications and the Live Activity sit; the activity's background is
/// the same colour, so it reads as part of the picture. A red warning
/// warms it towards red.
enum LockScreenStage {
    static func rgb(_ context: SceneContext?, severe: Bool) -> [Double] {
        var base: [Double]
        switch (context?.phase, context?.season) {
        case (.night?, _), (nil, _): base = [0.03, 0.04, 0.07]
        case (.dusk?, _): base = [0.12, 0.08, 0.12]
        case (.dawn?, _): base = [0.11, 0.09, 0.13]
        case (.day?, .winter?): base = [0.08, 0.10, 0.14]
        case (.day?, .autumn?): base = [0.11, 0.08, 0.05]
        case (.day?, _): base = [0.06, 0.10, 0.08]
        }
        if severe {
            let red: [Double] = [0.36, 0.04, 0.05]
            base = zip(base, red).map { $0 * 0.6 + $1 * 0.4 }
        }
        return base
    }

    private static let wallpaperKey = "WeatherWallpaperStage"

    /// The wallpaper's scene, so the activity matches the picture behind
    /// it even when the warning is for another page.
    static func remember(_ context: SceneContext) {
        UserDefaults.standard.set(["stage": rgb(context, severe: true), "at": Date().timeIntervalSince1970],
                                  forKey: wallpaperKey)
    }

    /// The last wallpaper's red stage, while it's likely still on (6 h).
    static var wallpaperStage: [Double]? {
        guard let saved = UserDefaults.standard.dictionary(forKey: wallpaperKey),
              let at = saved["at"] as? Double, Date().timeIntervalSince1970 - at < 6 * 3600 else { return nil }
        return saved["stage"] as? [Double]
    }
}
