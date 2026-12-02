import Charts
import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// Rain or snow in the next two hours, in 15-minute steps: a sentence
/// ("Rain starting around 14:15") over an intensity chart. Shown only when
/// some is expected.
public struct NextHourCard: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits
    public let now: Date

    public init(forecast: WeatherForecast, units: WeatherUnits, now: Date) {
        self.forecast = forecast
        self.units = units
        self.now = now
    }

    /// The steps from now on (mm/h), or nil when it's dry for two hours.
    public nonisolated static func steps(_ forecast: WeatherForecast, now: Date) -> [MinuteForecast]? {
        guard let minutes = forecast.minutely else { return nil }
        let upcoming = minutes.filter { $0.time.addingTimeInterval(15 * 60) > now }.prefix(9)
        guard upcoming.count >= 4, upcoming.contains(where: { $0.precipitation >= 0.05 }) else { return nil }
        return Array(upcoming)
    }

    public var body: some View {
        if let steps = Self.steps(forecast, now: now) {
            VStack(alignment: .leading, spacing: 10) {
                WeatherCardTitle(title: "Next-Hour Precipitation", systemImage: "umbrella.fill")
                Text(sentence(steps)).scaledFont(.headline)
                chart(steps)
                    .frame(height: 110)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .weatherPanel()
        }
    }

    private var kind: String {
        let snowing = forecast.upcomingHours(from: now, count: 3)
            .contains { WeatherCondition(code: $0.code).kind == .snow }
        return snowing ? "Snow" : "Rain"
    }

    private func sentence(_ steps: [MinuteForecast]) -> String {
        let zone = forecast.timeZone
        let wet = { (step: MinuteForecast) in step.precipitation >= 0.05 }
        let rate = (steps.map(\.precipitation).max() ?? 0) * 4
        let intensity = rate >= 7.6 ? "Heavy " : rate >= 2.5 ? "" : "Light "
        if let first = steps.first, wet(first) {
            if let stop = steps.first(where: { !wet($0) }) {
                return "\(kind) stopping around \(WeatherFormat.time(stop.time, in: zone))"
            }
            return "\(intensity)\(intensity.isEmpty ? kind : kind.lowercased()) for the next two hours"
        }
        guard let start = steps.first(where: wet) else { return "" }
        return "\(intensity)\(intensity.isEmpty ? kind : kind.lowercased()) starting around \(WeatherFormat.time(start.time, in: zone))"
    }

    /// Bars of intensity (mm/h) against light / moderate / heavy lines.
    private func chart(_ steps: [MinuteForecast]) -> some View {
        let zone = forecast.timeZone
        let top = max((steps.map(\.precipitation).max() ?? 0) * 4, 8)
        return Chart {
            ForEach(steps, id: \.time) { step in
                BarMark(x: .value("Time", step.time, unit: .minute),
                        y: .value("mm/h", step.precipitation * 4),
                        width: .fixed(16))
                    .foregroundStyle(Color(red: 0.45, green: 0.75, blue: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            ForEach([(2.5, "Light"), (7.6, "Heavy")], id: \.0) { level, _ in
                RuleMark(y: .value("Level", level))
                    .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .leading, values: [1.2, 5, 10].filter { $0 < top }) { value in
                AxisValueLabel {
                    let v = value.as(Double.self) ?? 0
                    Text(v < 2.5 ? "Light" : v < 7.6 ? "Mod." : "Heavy")
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: steps.enumerated().filter { $0.offset % 2 == 0 }.map(\.element.time)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date == steps.first?.time ? "Now" : WeatherFormat.time(date, in: zone))
                    }
                }
            }
        }
        .foregroundStyle(.white)
    }
}
