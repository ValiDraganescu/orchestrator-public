import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// What the app shares with its widgets (and its background refresh)
/// through the App Group: the pages in order, their last forecasts and
/// the temperature unit. The app writes it whenever any of those change;
/// the widget reads it and refreshes stale forecasts itself.
public struct WeatherSnapshot: Codable {
    public var places: [WeatherPlace]
    public var forecasts: [String: WeatherForecast]
    public var fahrenheit: Bool

    public static let appGroup = "group.com.valentineos.orchestratoriOS"

    /// In the App Group; in the app's own folder when the build has no App
    /// Group (signed without it), so the background check still works.
    private static var url: URL? {
        let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        let own = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return (shared ?? own)?.appendingPathComponent("weather-snapshot.json")
    }

    public static func load() -> WeatherSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WeatherSnapshot.self, from: data)
    }

    public func save(reloadWidgets: Bool = true) {
        guard let url = Self.url, let data = try? JSONEncoder().encode(trimmed()) else { return }
        try? data.write(to: url, options: .atomic)
        #if canImport(WidgetKit)
        if reloadWidgets { WidgetCenter.shared.reloadAllTimelines() }
        #endif
    }

    /// Widgets only need from yesterday's end onwards; keeps the file small.
    private func trimmed() -> WeatherSnapshot {
        var copy = self
        let cutoff = Date().addingTimeInterval(-3 * 3600)
        for (id, forecast) in forecasts {
            var f = forecast
            f.hourly = f.hourly.filter { $0.time >= cutoff }
            f.daily = f.daily.filter { $0.date >= cutoff.addingTimeInterval(-86_400) }
            copy.forecasts[id] = f
        }
        return copy
    }
}
