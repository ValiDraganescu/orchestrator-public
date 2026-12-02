import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// Today against what's usual for the date (30-year means): the high's
/// difference as the headline, the high and low side by side with their
/// averages, and the usual rain for this time of year.
public struct AveragesCard: View {
    public let forecast: WeatherForecast
    public let normals: ClimateNormals
    public let units: WeatherUnits
    public let now: Date

    public var body: some View {
        if let today = forecast.today(at: now), let normal = normals.normal(on: now, in: forecast.timeZone) {
            let difference = Int((units.degrees(today.high) - units.degrees(normal.high)).rounded())
            WeatherCard(title: "Averages", systemImage: "chart.line.uptrend.xyaxis") {
                Text(difference == 0 ? "Usual" : "\(difference > 0 ? "+" : "−")\(abs(difference))°")
                    .scaledFont(.system(size: 34, weight: .medium))
                Text(difference == 0 ? "Today's high is about average."
                     : "Today's high is \(abs(difference))° \(difference > 0 ? "above" : "below") the average high.")
                    .scaledFont(.subheadline)
                VStack(spacing: 8) {
                    row("Today", low: today.low, high: today.high, bold: true)
                    row("Average", low: normal.low, high: normal.high, bold: false)
                }
                .padding(.top, 2)
                Text("Usually \(units.precipitationAmount(normal.precipitation)) of rain a day this time of year. Averages for 1996–2025.")
                    .scaledFont(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
    }

    private func row(_ label: String, low: Double, high: Double, bold: Bool) -> some View {
        HStack {
            Text(label).foregroundStyle(.white.opacity(bold ? 1 : 0.7))
            Spacer()
            Text("Min \(units.temperature(low))").foregroundStyle(.white.opacity(0.7))
            Text("Max \(units.temperature(high))").frame(width: 72, alignment: .trailing)
        }
        .scaledFont(.subheadline.weight(bold ? .semibold : .regular))
        .monospacedDigit()
    }
}
