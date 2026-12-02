import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Detail mode of the Reminders pane: the full title, the note (links
/// clickable), the schedule facts, every upcoming occurrence with its
/// planned alarms, and completed history. Replaces the list in place;
/// `onBack` returns to it.
struct ReminderDetailView: View {
    @ObservedObject private var store = ReminderStore.shared
    let reminderID: String
    let onBack: () -> Void

    private static let accent = Color(red: 0xf5 / 255.0, green: 0x9e / 255.0, blue: 0x0b / 255.0)
    private static let occurrenceFormat = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()
    private static let shortFormat = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let r = store.reminder(reminderID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        titleBlock(r)
                        if let note = r.note, !note.isEmpty {
                            Text(Self.linked(note))
                                .scaledFont(.system(size: 13)).lineSpacing(3)
                                .foregroundStyle(.primary.opacity(0.8))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
                        }
                        facts(r)
                        occurrences(r)
                        history(r)
                    }
                    .padding(.horizontal, AppShellTokens.paddingXL)
                    .padding(.top, AppShellTokens.paddingXL)
                    .padding(.bottom, AppShellTokens.paddingXXL)
                }
            } else {
                Text("This reminder was deleted.").foregroundStyle(AppShellTokens.secondaryInk).scaledFont(.system(size: 12)).padding()
            }
        }
        .background(AppShellTokens.sidebarBackground, in: Rectangle())
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left").scaledFont(.system(size: 11, weight: .bold))
                    Text("Reminders").scaledFont(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .buttonStyle(.plain)
            Spacer()
            if let r = store.reminder(reminderID), !r.completed {
                Button("Mark done") { Task { _ = try? await store.complete(id: reminderID) } }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            Button("Delete", role: .destructive) {
                Task { _ = try? await store.delete(id: reminderID); onBack() }
            }
            .buttonStyle(.bordered).controlSize(.small).tint(.red)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    private func titleBlock(_ r: Reminder) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(r.completed ? "DONE" : (r.recurrence.map { "REPEATS " + Self.frequencyWord($0).uppercased() } ?? "ONE-TIME"))
                    .scaledFont(.system(size: 11, weight: .bold)).kerning(0.4).foregroundStyle(Self.accent)
                if let next = ReminderSchedule.nextOccurrence(of: r, from: Date()) {
                    Text("· next \(next.formatted(Self.occurrenceFormat))")
                        .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Text(Self.linked(r.title))
                .scaledFont(.system(size: 18, weight: .bold)).lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func facts(_ r: Reminder) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fact("Due", r.dueDate.map { $0.formatted(Self.occurrenceFormat) } ?? r.dueAt)
            if let rec = r.recurrence { fact("Repeats", Self.recurrenceLabel(rec)) }
            fact("Pre-alerts", r.preAlerts.sorted(by: >).map { $0 == 0 ? "at due" : ReminderOffset.humanLead($0).replacingOccurrences(of: "in ", with: "") }.joined(separator: " · "))
            if let c = AlarmDates.parse(r.createdAt) { fact("Created", c.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())) }
        }
    }

    private func fact(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(k).foregroundStyle(AppShellTokens.secondaryInk).frame(width: 88, alignment: .leading)
            Text(v).textSelection(.enabled)
        }
        .scaledFont(.system(size: 12))
    }

    private func occurrences(_ r: Reminder) -> some View {
        let now = Date()
        let dates = ReminderSchedule.occurrences(of: r, from: now, limit: 8)
        let alerts = store.liveAlerts(for: r.id)
        return VStack(alignment: .leading, spacing: 8) {
            sectionLabel("OCCURRENCES")
            if dates.isEmpty {
                Text(r.completed ? "Completed — nothing planned." : "No upcoming occurrences.")
                    .scaledFont(.system(size: 12)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            ForEach(Array(dates.enumerated()), id: \.element) { i, d in
                let mine = alerts.filter { $0.alert.occurrenceDate == d }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(d.formatted(Self.occurrenceFormat)).scaledFont(.system(size: 13, weight: .semibold))
                        if i == 0 {
                            Text("NEXT").scaledFont(.system(size: 10, weight: .bold)).kerning(0.4)
                                .foregroundStyle(Self.accent)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Self.accent, lineWidth: 1))
                        }
                    }
                    if mine.isEmpty {
                        row(color: .gray, "Alarms will be created closer to the date")
                    }
                    ForEach(mine) { a in
                        row(color: statusColor(a), alertLabel(a))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppShellTokens.contentBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard))
                .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
            }
        }
    }

    private func history(_ r: Reminder) -> some View {
        Group {
            if r.completed, let d = r.dueDate {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("HISTORY")
                    row(color: .gray, "\(d.formatted(Self.occurrenceFormat)) · done")
                }
            } else if let through = r.completedThrough.flatMap(AlarmDates.parse) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("HISTORY")
                    row(color: .gray, "Done through \(through.formatted(Self.occurrenceFormat))")
                }
            }
        }
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s).scaledFont(.system(size: 11, weight: .bold)).kerning(0.4).foregroundStyle(AppShellTokens.secondaryInk)
    }

    private func row(color: Color, _ text: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).scaledFont(.system(size: 12)).foregroundStyle(.primary.opacity(0.75))
        }
    }

    private func alertLabel(_ a: ReminderStore.AlertRecord) -> String {
        let when = a.alert.fireDate.map { $0.formatted(Self.shortFormat) } ?? a.alert.fireAt
        let lead = a.alert.offset == 0 ? "at due" : ReminderOffset.humanLead(a.alert.offset).replacingOccurrences(of: "in ", with: "") + " before"
        let status: String
        switch a.status {
        case "scheduled": status = "on \(a.deviceName ?? "iPhone")"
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

    static func frequencyWord(_ r: ReminderRecurrence) -> String {
        switch r.frequency {
        case .daily: return r.interval == 1 ? "daily" : "every \(r.interval) days"
        case .weekly: return r.interval == 1 ? "weekly" : "every \(r.interval) weeks"
        case .monthly: return r.interval == 1 ? "monthly" : "every \(r.interval) months"
        case .yearly: return r.interval == 1 ? "yearly" : "every \(r.interval) years"
        }
    }

    static func recurrenceLabel(_ r: ReminderRecurrence) -> String {
        var s = frequencyWord(r).prefix(1).uppercased() + frequencyWord(r).dropFirst()
        if let days = r.daysOfWeek, !days.isEmpty {
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            s += " on " + days.sorted().compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ")
        }
        if let c = r.count { s += " · \(c)×" }
        if let u = r.until.flatMap(AlarmDates.parse) { s += " · until \(u.formatted(.dateTime.day().month(.abbreviated).year()))" }
        return s
    }

    /// URLs in `text` become tappable links (SwiftUI opens them via `openURL`).
    static func linked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        let ns = text as NSString
        for m in det.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = m.url, let range = Range(m.range, in: out) else { continue }
            out[range].link = url
            out[range].foregroundColor = accent
            out[range].underlineStyle = .single
        }
        return out
    }
}
