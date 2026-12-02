import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// Ten days: name, icon (rain chance under it), low, a range bar placed
/// on the span of all ten days, high. Today's bar marks the temperature now.
public struct DailyForecastCard: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits
    public let now: Date

    public init(forecast: WeatherForecast, units: WeatherUnits, now: Date) {
        self.forecast = forecast
        self.units = units
        self.now = now
    }

    @Environment(\.openWeatherDetail) private var openDetail

    public var body: some View {
        let days = forecast.days(from: now)
        let lowest = days.map(\.low).min() ?? 0
        let highest = days.map(\.high).max() ?? 1
        WeatherCard(title: "\(days.count)-Day Forecast", systemImage: "calendar") {
            VStack(spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.element.date) { index, day in
                    Button { openDetail(WeatherDetailRequest(day: index, metric: .conditions)) } label: {
                        row(day, isToday: index == 0, lowest: lowest, highest: highest)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < days.count - 1 {
                        Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5)
                    }
                }
            }
        }
    }

    private func row(_ day: DayForecast, isToday: Bool, lowest: Double, highest: Double) -> some View {
        HStack(spacing: 10) {
            // Noon of the day, so the place's time zone can't tip it into the next or previous date.
            let noon = day.date.addingTimeInterval(43_200)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(WeatherFormat.dayMonth(noon, in: forecast.timeZone))
                    .scaledFont(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.6))
                Text(isToday ? "Today" : WeatherFormat.weekday(noon, in: forecast.timeZone))
                    .scaledFont(.title3.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 106, alignment: .leading)
            VStack(spacing: 0) {
                Image(systemName: day.symbol)
                    .symbolRenderingMode(.multicolor)
                    .scaledFont(.title3)
                if let probability = day.precipitationProbability, probability >= 20 {
                    Text("\(Int(probability.rounded(.down) / 10) * 10)%")
                        .scaledFont(.caption2.weight(.bold))
                        .foregroundStyle(Color(red: 0.5, green: 0.85, blue: 1))
                        // "100%" is wider than the icon's column on the Mac
                        // (and at bigger text): let it overhang, never "10…".
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(width: 34, height: 40)
            Text(units.temperature(day.low))
                .scaledFont(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 42, alignment: .trailing)
            TemperatureRangeBar(low: day.low, high: day.high, lowest: lowest, highest: highest,
                                current: isToday ? forecast.current.temperature : nil)
            Text(units.temperature(day.high))
                .scaledFont(.title3.weight(.medium))
                .frame(width: 42, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }
}

/// The day's low…high as a coloured capsule on the ten-day span; the
/// colours come from one gradient laid across the whole span, so a warm
/// day shows warm colours and a cold one cold.
public struct TemperatureRangeBar: View {
    public let low: Double
    public let high: Double
    public let lowest: Double
    public let highest: Double
    public var current: Double?

    public var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let span = max(highest - lowest, 1)
            let x0 = (low - lowest) / span * width
            let x1 = max((high - lowest) / span * width, x0 + 5)
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.2))
                LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 0.2).map { Self.color(lowest + span * $0) },
                               startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) {
                        Capsule().frame(width: x1 - x0).offset(x: x0)
                    }
                if let current {
                    let x = min(max((current - lowest) / span * width, x0), x1)
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(.black.opacity(0.3), lineWidth: 1.5))
                        .frame(width: 7, height: 7)
                        .offset(x: min(max(x - 3.5, 0), width - 7))
                }
            }
        }
        .frame(height: 5)
    }

    /// Celsius → the colour the temperature reads as.
    public static func color(_ celsius: Double) -> Color {
        let stops: [(Double, (Double, Double, Double))] = [
            (-10, (0.35, 0.45, 1.0)), (0, (0.3, 0.75, 1.0)), (10, (0.45, 0.85, 0.65)),
            (18, (0.95, 0.85, 0.3)), (26, (1.0, 0.6, 0.2)), (34, (0.95, 0.3, 0.25)),
        ]
        guard let firstStop = stops.first, let lastStop = stops.last else { return .white }
        if celsius <= firstStop.0 { return rgb(firstStop.1) }
        if celsius >= lastStop.0 { return rgb(lastStop.1) }
        for (a, b) in zip(stops, stops.dropFirst()) where celsius <= b.0 {
            let t = (celsius - a.0) / (b.0 - a.0)
            return Color(red: a.1.0 + (b.1.0 - a.1.0) * t,
                         green: a.1.1 + (b.1.1 - a.1.1) * t,
                         blue: a.1.2 + (b.1.2 - a.1.2) * t)
        }
        return rgb(lastStop.1)
    }

    private static func rgb(_ c: (Double, Double, Double)) -> Color { Color(red: c.0, green: c.1, blue: c.2) }
}
