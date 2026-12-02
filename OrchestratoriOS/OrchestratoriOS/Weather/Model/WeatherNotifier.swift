import BackgroundTasks
import Foundation
import UserNotifications

/// Weather notifications, both off until switched on in the city list's
/// menu:
/// - **Rain**: precipitation about to start (within the hour) at the first
///   page's place (My Location, else the first city), from the 15-minute
///   forecast. At most one every three hours per place.
/// - **Severe weather**: a new warning (MeteoAlarm / NWS) for any page.
///   Warnings already seen in the app aren't announced again.
/// Checks run in a `BGAppRefreshTask`; iOS decides when (typically every
/// 15–60 minutes for an app in daily use), so a rain heads-up can be late.
enum WeatherNotifier {
    static let taskIdentifier = "com.valentineos.orchestratoriOS.weather"

    enum Keys {
        static let rain = "WeatherNotifyRain"
        static let alerts = "WeatherNotifyAlerts"
        static let seenAlerts = "WeatherSeenAlerts"
        static let lastRain = "WeatherLastRainNotice"
    }

    static var rainEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.rain) }
    static var alertsEnabled: Bool { UserDefaults.standard.bool(forKey: Keys.alerts) }

    /// Ask once for permission; false when the user said no.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    // MARK: - Background task

    static let redAlertCategory = "weather-red-alert"
    static let showOnLockScreenAction = "show-on-lock-screen"

    static func register() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        let show = UNNotificationAction(identifier: showOnLockScreenAction, title: "Show on Lock Screen",
                                        options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: redAlertCategory, actions: [show], intentIdentifiers: []),
        ])
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            schedule()
            let work = Task {
                await check()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Ask iOS for the next wake-up. Also keeps the widgets' forecast fresh,
    /// so it's scheduled even with notifications off.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// One background pass: refresh the shared forecasts, the warnings
    /// (also with notifications off: they drive the red-warning Live
    /// Activity), then notify.
    static func check() async {
        guard var snapshot = WeatherSnapshot.load(), !snapshot.places.isEmpty else { return }
        let units = WeatherUnits(fahrenheit: snapshot.fahrenheit)
        // The first page gets a fresh forecast (rain heads-up + widgets).
        if let first = snapshot.places.first,
           let fresh = try? await WeatherClient.forecast(latitude: first.latitude, longitude: first.longitude) {
            snapshot.forecasts[first.id] = fresh
            snapshot.save()
            if rainEnabled { await noticeRain(at: first, forecast: fresh, units: units) }
        }
        guard !Task.isCancelled else { return }
        let alerts = await refreshAlerts(for: snapshot.places)
        await SevereWeatherLiveActivity.sync(alerts: alerts, mayStart: true)
        guard alertsEnabled else { return }
        for place in snapshot.places {
            await announce(alerts[place.id] ?? [], at: place, zone: snapshot.forecasts[place.id]?.timeZone ?? .current)
        }
    }

    /// Every page's warnings, fetched together and saved for the app.
    static func refreshAlerts(for places: [WeatherPlace]) async -> [String: [WeatherAlert]] {
        var alerts = WeatherStore.savedAlerts()
        await withTaskGroup(of: (String, [WeatherAlert]?).self) { group in
            for place in places {
                group.addTask {
                    (place.id, await WeatherAlertsClient.alerts(latitude: place.latitude, longitude: place.longitude))
                }
            }
            // A feed that failed keeps the place's saved warnings.
            for await (id, list) in group { if let list { alerts[id] = list } }
        }
        let keep = Set(places.map(\.id))
        alerts = alerts.filter { keep.contains($0.key) }
        WeatherStore.storeAlerts(alerts)
        return alerts
    }

    // MARK: - Rain

    private static func noticeRain(at place: WeatherPlace, forecast: WeatherForecast, units: WeatherUnits) async {
        let now = Date()
        guard let steps = NextHourCard.steps(forecast, now: now),
              let first = steps.first, first.precipitation < 0.05,
              let start = steps.first(where: { $0.precipitation >= 0.05 }),
              start.time <= now.addingTimeInterval(65 * 60) else { return }
        var last = UserDefaults.standard.dictionary(forKey: Keys.lastRain) as? [String: Double] ?? [:]
        if let previous = last[place.id], now.timeIntervalSince1970 - previous < 3 * 3600 { return }
        last[place.id] = now.timeIntervalSince1970
        UserDefaults.standard.set(last, forKey: Keys.lastRain)

        let snow = forecast.upcomingHours(from: now, count: 2).contains { WeatherCondition(code: $0.code).kind == .snow }
        let peak = (steps.map(\.precipitation).max() ?? 0) * 4
        let strength = peak >= 7.6 ? "Heavy " : peak >= 2.5 ? "" : "Light "
        let kind = snow ? "snow" : "rain"
        let content = UNMutableNotificationContent()
        content.title = place.isCurrentLocation ? "\(place.name) (My Location)" : place.name
        content.body = "\(strength.isEmpty ? kind.capitalized : strength + kind) starting around "
            + "\(WeatherFormat.time(start.time, in: forecast.timeZone)). "
            + "About \(units.precipitationAmount(steps.map(\.precipitation).reduce(0, +))) in the next two hours."
        content.sound = .default
        content.threadIdentifier = "weather-rain"
        try? await UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: "rain-\(place.id)-\(Int(now.timeIntervalSince1970))",
                                       content: content, trigger: nil))
    }

    // MARK: - Warnings

    /// Remember warnings the user has seen in the app (no notification for those).
    static func markSeen(_ alerts: [WeatherAlert]) {
        var seen = UserDefaults.standard.stringArray(forKey: Keys.seenAlerts) ?? []
        let new = alerts.map(\.id).filter { !seen.contains($0) }
        guard !new.isEmpty else { return }
        seen.append(contentsOf: new)
        UserDefaults.standard.set(Array(seen.suffix(300)), forKey: Keys.seenAlerts)
    }

    private static func announce(_ alerts: [WeatherAlert], at place: WeatherPlace, zone: TimeZone) async {
        let seen = Set(UserDefaults.standard.stringArray(forKey: Keys.seenAlerts) ?? [])
        let fresh = alerts.filter { !seen.contains($0.id) && $0.isActive(at: Date()) }
        markSeen(fresh)
        for alert in fresh {
            let content = UNMutableNotificationContent()
            content.title = "\(alert.title) · \(place.name)"
            content.body = [WeatherAlertsCard.timing(alert, in: zone, withSender: false), alert.headline]
                .compactMap { $0 }.joined(separator: ". ")
            content.sound = .default
            content.interruptionLevel = alert.level >= .orange ? .timeSensitive : .active
            content.threadIdentifier = "weather-alerts"
            if alert.level == .red {
                content.categoryIdentifier = redAlertCategory
                content.userInfo = ["alertID": alert.id]
            }
            try? await UNUserNotificationCenter.current()
                .add(UNNotificationRequest(identifier: "alert-\(alert.id)", content: content, trigger: nil))
        }
    }
}

/// Shows weather notifications in the app too, and opens a red warning's
/// Live Activity when its notification (or "Show on Lock Screen") is
/// tapped: the app is in the foreground then, which iOS requires to start one.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        guard content.categoryIdentifier == WeatherNotifier.redAlertCategory,
              let id = content.userInfo["alertID"] as? String,
              response.actionIdentifier == WeatherNotifier.showOnLockScreenAction
                || response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        // Give the app a moment to become active.
        try? await Task.sleep(for: .milliseconds(800))
        await SevereWeatherLiveActivity.sync(mayStart: true, force: id)
    }
}
