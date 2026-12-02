import Foundation

/// A severe-weather warning for a place, from MeteoAlarm (Europe) or the
/// US National Weather Service.
public struct WeatherAlert: Codable, Identifiable, Hashable {
    public enum Level: Int, Codable, Comparable {
        /// MeteoAlarm yellow / NWS minor–moderate.
        case yellow = 2
        /// MeteoAlarm orange / NWS severe.
        case orange = 3
        /// MeteoAlarm red / NWS extreme.
        case red = 4

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        public var name: String {
            switch self {
            case .yellow: "Yellow"
            case .orange: "Orange"
            case .red: "Red"
            }
        }
    }

    public var id: String
    /// "Rain", "Wind", "Heat"…
    public var event: String
    public var level: Level
    public var headline: String?
    public var description: String?
    public var instruction: String?
    public var onset: Date?
    public var expires: Date?
    /// "Administrația Națională de Meteorologie", "NWS Seattle"…
    public var sender: String?
    public var web: URL?

    /// "Orange Rain Warning".
    public var title: String { "\(level.name) \(event) Warning" }

    public func isActive(at now: Date) -> Bool {
        (expires ?? .distantFuture) > now
    }

    /// In force now (not just announced for later).
    public func isInForce(at now: Date) -> Bool {
        isActive(at: now) && (onset ?? .distantPast) <= now
    }
}
