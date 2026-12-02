import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// Severe-weather warnings at the top of the page, worst first; tap one
/// for the full text.
public struct WeatherAlertsCard: View {
    public let alerts: [WeatherAlert]
    public let timeZone: TimeZone

    public init(alerts: [WeatherAlert], timeZone: TimeZone) {
        self.alerts = alerts
        self.timeZone = timeZone
    }

    @State private var shown: WeatherAlert?

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WeatherCardTitle(title: alerts.count == 1 ? "Severe Weather" : "Severe Weather · \(alerts.count)",
                             systemImage: "exclamationmark.triangle.fill")
            ForEach(alerts) { alert in
                Button { shown = alert } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .scaledFont(.title3)
                            .foregroundStyle(alert.level.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alert.title).scaledFont(.headline)
                            Text(Self.timing(alert, in: timeZone, withSender: false))
                                .scaledFont(.footnote)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .scaledFont(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.top, 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .weatherPanel()
        .overlay(alignment: .leading) {
            // A stripe in the worst level's colour.
            RoundedRectangle(cornerRadius: 2)
                .fill((alerts.map(\.level).max() ?? .yellow).color)
                .frame(width: 4)
                .padding(.vertical, 16)
        }
        .sheet(item: $shown) { alert in
            WeatherAlertDetail(alert: alert, timeZone: timeZone)
        }
    }

    /// "Until Thu 10:00" / "From 14:00 until Fri 06:00".
    public nonisolated static func timing(_ alert: WeatherAlert, in zone: TimeZone, withSender: Bool = true) -> String {
        let now = Date()
        var parts: [String] = []
        if let onset = alert.onset, onset > now { parts.append("From \(moment(onset, zone))") }
        else if let onset = alert.onset, onset <= now { parts.append("In force") }
        if let expires = alert.expires { parts.append((parts.isEmpty ? "Until " : "until ") + moment(expires, zone)) }
        if withSender, let sender = alert.sender, !sender.isEmpty { parts.append("· \(sender)") }
        return parts.joined(separator: " ")
    }

    public nonisolated static func moment(_ date: Date, _ zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let time = WeatherFormat.time(date, in: zone)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInTomorrow(date) { return "tomorrow \(time)" }
        return "\(WeatherFormat.weekday(date, in: zone)) \(time)"
    }
}

private struct WeatherAlertDetail: View {
    public let alert: WeatherAlert
    public let timeZone: TimeZone
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .scaledFont(.largeTitle)
                            .foregroundStyle(alert.level.color)
                        VStack(alignment: .leading) {
                            Text(alert.title).scaledFont(.title2.weight(.semibold))
                            Text(WeatherAlertsCard.timing(alert, in: timeZone))
                                .scaledFont(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if let headline = alert.headline { Text(headline).scaledFont(.headline) }
                    if let description = alert.description { Text(description) }
                    if let instruction = alert.instruction {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("What to do").scaledFont(.headline)
                            Text(instruction)
                        }
                    }
                    if let web = alert.web {
                        Link("More from \(alert.sender ?? "the weather service")", destination: web)
                    }
                    Text((alert.sender.map { "Issued by \($0). " } ?? "")
                         + "Warnings come from MeteoAlarm in Europe and the National Weather Service in the US.")
                        .scaledFont(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}

extension WeatherAlert.Level {
    public var color: Color {
        switch self {
        case .yellow: Color(red: 1, green: 0.84, blue: 0.1)
        case .orange: Color(red: 1, green: 0.55, blue: 0.1)
        case .red: Color(red: 1, green: 0.25, blue: 0.2)
        }
    }
}
