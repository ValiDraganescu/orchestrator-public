import Foundation

/// The moon's phase from its mean synodic month (no network needed):
/// good to well under a day, which is all a phase name needs.
public struct MoonPhase {
    public static let synodicMonth = 29.530588853
    /// A known new moon: 2000-01-06 18:14 UTC.
    private static let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    /// Days since the last new moon.
    public let age: Double

    public init(date: Date) {
        let days = date.timeIntervalSince(Self.referenceNewMoon) / 86_400
        let age = days.truncatingRemainder(dividingBy: Self.synodicMonth)
        self.age = age < 0 ? age + Self.synodicMonth : age
    }

    /// Lit fraction of the disc, 0…1.
    public var illumination: Double { (1 - cos(2 * .pi * age / Self.synodicMonth)) / 2 }

    public var name: String { Self.phases[phaseIndex].name }
    public var symbol: String { Self.phases[phaseIndex].symbol }

    public var daysUntilFullMoon: Int {
        let half = Self.synodicMonth / 2
        let remaining = age <= half ? half - age : Self.synodicMonth - age + half
        return Int(remaining.rounded())
    }

    private var phaseIndex: Int {
        Int((age / Self.synodicMonth * 8).rounded()) % 8
    }

    private static let phases: [(name: String, symbol: String)] = [
        ("New Moon", "moonphase.new.moon"),
        ("Waxing Crescent", "moonphase.waxing.crescent"),
        ("First Quarter", "moonphase.first.quarter"),
        ("Waxing Gibbous", "moonphase.waxing.gibbous"),
        ("Full Moon", "moonphase.full.moon"),
        ("Waning Gibbous", "moonphase.waning.gibbous"),
        ("Last Quarter", "moonphase.last.quarter"),
        ("Waning Crescent", "moonphase.waning.crescent"),
    ]
}
