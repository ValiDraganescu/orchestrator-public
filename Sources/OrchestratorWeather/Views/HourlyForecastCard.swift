import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// A one-sentence outlook, then the next 24 hours left to right ("Now"
/// first) with sunrise and sunset slotted in at their minute.
public struct HourlyForecastCard: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits
    public let now: Date

    public init(forecast: WeatherForecast, units: WeatherUnits, now: Date) {
        self.forecast = forecast
        self.units = units
        self.now = now
    }

    public var body: some View {
        WeatherCard {
            Text("Hourly Forecast")
                .scaledFont(.title2)
            Text(Self.summary(forecast, units: units, now: now))
                .scaledFont(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(entries) { entry in
                        column(entry).frame(width: 70)
                    }
                }
                .padding(.top, 6)
            }
            // `.never`: the Mac shows `.hidden` bars with "always show scroll bars".
            .scrollIndicators(.never)
        }
    }

    fileprivate struct Entry: Identifiable {
        public enum Kind { case hour(HourForecast, isNow: Bool), sunrise, sunset }
        public let time: Date
        public let kind: Kind
        public var id: String { "\(time.timeIntervalSince1970)-\(kind.tag)" }
    }

    private var entries: [Entry] {
        let hours = forecast.upcomingHours(from: now)
        guard let last = hours.last else { return [] }
        var list = hours.enumerated().map { Entry(time: $0.element.time, kind: .hour($0.element, isNow: $0.offset == 0)) }
        for day in forecast.daily {
            if let rise = day.actualSunrise, rise > now, rise <= last.time { list.append(Entry(time: rise, kind: .sunrise)) }
            if let set = day.actualSunset, set > now, set <= last.time { list.append(Entry(time: set, kind: .sunset)) }
        }
        return list.sorted { $0.time < $1.time }
    }

    @ViewBuilder
    private func column(_ entry: Entry) -> some View {
        let zone = forecast.timeZone
        VStack(spacing: 8) {
            switch entry.kind {
            case .hour(let hour, let isNow):
                symbolBlock(hour.symbol,
                            probability: hour.precipitationProbability,
                            amount: hour.precipitation >= 0.1 ? units.precipitationAmount(hour.precipitation) : nil,
                            highlighted: isNow)
                Text(isNow ? "Now" : WeatherFormat.hour(hour.time, in: zone))
                    .scaledFont(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                Text(units.temperature(isNow ? forecast.current.temperature : hour.temperature))
                    .scaledFont(.title2)
            case .sunrise, .sunset:
                symbolBlock(entry.kind.isSunrise ? "sunrise" : "sunset", probability: nil, amount: nil, highlighted: false)
                Text(WeatherFormat.time(entry.time, in: zone))
                    .scaledFont(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                Text(entry.kind.isSunrise ? "Sunrise" : "Sunset")
                    .scaledFont(.subheadline)
                    .frame(height: 28)
            }
        }
    }

    /// The condition in a glass circle, the rain chance and amount under it.
    private func symbolBlock(_ symbol: String, probability: Double?, amount: String?, highlighted: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol.replacingOccurrences(of: ".fill", with: ""))
                .scaledFont(.system(size: 20, weight: .regular))
                .frame(width: 50, height: 50)
                .background(Circle().fill(.white.opacity(highlighted ? 0.32 : 0.16)))
                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.8))
            Text(probability.map { $0 >= 20 ? "\(Int($0.rounded(.down) / 10) * 10)%" : " " } ?? " ")
                .scaledFont(.caption2.weight(.bold))
                .foregroundStyle(Color(red: 0.6, green: 0.88, blue: 1))
            Text(amount ?? " ")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.6, green: 0.88, blue: 1).opacity(0.8))
                .lineLimit(1)
        }
    }

    /// "Rain expected around 15:00." / "Cloudy conditions will continue
    /// for the rest of the day." + gusts when they're notable.
    public static func summary(_ forecast: WeatherForecast, units: WeatherUnits, now: Date) -> String {
        let zone = forecast.timeZone
        let condition = forecast.condition
        var sentence: String
        switch forecast.precipitationOutlook(from: now) {
        case .ongoing(let wet, let endsAt):
            if let endsAt {
                sentence = "\(wet.sentenceName) expected to end \(around(endsAt, now: now, in: zone))."
            } else {
                sentence = "\(wet.sentenceName) expected to continue for the next 24 hours."
            }
        case .starts(let wet, let at):
            sentence = "\(wet.sentenceName) expected \(around(at, now: now, in: zone))."
        case .none:
            sentence = "\(condition.sentenceName) conditions will continue for the rest of the day."
        }
        if forecast.current.windGusts >= 30 {
            sentence += " Wind gusts are up to \(units.wind(forecast.current.windGusts))."
        }
        return sentence
    }

    /// "around 15:00", or "tomorrow around 11:00" once the hour is on the
    /// place's next day (QA 2026-11-17: at 12:08 "around 11:00" read as the past).
    public static func around(_ time: Date, now: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let clock = WeatherFormat.time(time, in: zone)
        return calendar.isDate(time, inSameDayAs: now) ? "around \(clock)" : "tomorrow around \(clock)"
    }
}

private extension HourlyForecastCard.Entry.Kind {
    var tag: String {
        switch self {
        case .hour: return "h"
        case .sunrise: return "r"
        case .sunset: return "s"
        }
    }

    var isSunrise: Bool {
        if case .sunrise = self { return true }
        return false
    }
}
