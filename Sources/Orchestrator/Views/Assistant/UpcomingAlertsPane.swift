import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Right-hand pane in the Assistant tab: every reminder (`ReminderStore`,
/// live) with its next occurrence, recurrence, and the alarms already
/// planned on the phone with their delivery status.
struct UpcomingAlertsPane: View {
    @ObservedObject private var store = ReminderStore.shared
    @State private var selectedID: String?

    var body: some View {
        if let id = selectedID {
            ReminderDetailView(reminderID: id) { selectedID = nil }
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reminders")
                    .scaledFont(.system(size: 12, weight: .semibold))
                Spacer()
                Button { Task { await store.deliver() } } label: {
                    Image(systemName: "arrow.clockwise").scaledFont(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .help("Re-send to the phone")
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            Divider()
            List {
                let live = store.list(includeCompleted: false)
                if live.isEmpty {
                    Text("No reminders. Ask the assistant to set one — it rings on the phone like a Clock alarm.")
                        .foregroundStyle(AppShellTokens.secondaryInk).scaledFont(.system(size: 11))
                }
                ForEach(live) { r in
                    ReminderRow(reminder: r, alerts: store.liveAlerts(for: r.id))
                        .contentShape(Rectangle())
                        .onTapGesture { selectedID = r.id }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(AppShellTokens.sidebarBackground, in: Rectangle())
    }
}

private struct ReminderRow: View {
    let reminder: Reminder
    let alerts: [ReminderStore.AlertRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: reminder.isRepeating ? "repeat" : "alarm.fill")
                    .scaledFont(.system(size: 10)).foregroundStyle(.orange)
                Text(reminder.title).scaledFont(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            if let next = ReminderSchedule.nextOccurrence(of: reminder, from: Date()) {
                Text(next, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                    .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            if let rec = reminder.recurrence {
                Text(Self.recurrenceLabel(rec)).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            ForEach(alerts.prefix(6)) { a in
                HStack(spacing: 4) {
                    Circle().fill(statusColor(a)).frame(width: 6, height: 6)
                    Text(alertLabel(a)).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(1)
                }
                .help(a.lastError ?? "")
            }
            if alerts.count > 6 {
                Text("+\(alerts.count - 6) more").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .padding(.vertical, 2)
    }

    private func alertLabel(_ a: ReminderStore.AlertRecord) -> String {
        let when = a.alert.fireDate.map {
            $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        } ?? a.alert.fireAt
        let lead = a.alert.offset == 0 ? "at due" : ReminderOffset.humanLead(a.alert.offset).replacingOccurrences(of: "in ", with: "")
        let status: String
        switch a.status {
        case "scheduled": status = "on \(a.deviceName ?? "phone")"
        case "failed": status = "phone refused"
        default: status = "waiting for the phone"
        }
        return "\(when) · \(lead) · \(status)"
    }

    private func statusColor(_ a: ReminderStore.AlertRecord) -> Color {
        switch a.status {
        case "scheduled": return .green
        case "failed": return .red
        default: return .yellow
        }
    }

    static func recurrenceLabel(_ r: ReminderRecurrence) -> String {
        let unit: String
        switch r.frequency {
        case .daily: unit = "day"
        case .weekly: unit = "week"
        case .monthly: unit = "month"
        case .yearly: unit = "year"
        }
        var s = r.interval == 1 ? "Every \(unit)" : "Every \(r.interval) \(unit)s"
        if let days = r.daysOfWeek, !days.isEmpty {
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            s += " on " + days.sorted().compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ")
        }
        if let c = r.count { s += " · \(c)×" }
        return s
    }
}
