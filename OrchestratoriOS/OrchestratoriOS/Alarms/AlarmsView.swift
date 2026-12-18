import SwiftUI

/// Reminders tab: the alarms the Mac has asked this phone to ring (one
/// per reminder occurrence × pre-alert), AlarmKit permission state, the
/// link to the Mac, and a manual sync. Alarms are created from the Mac
/// (the assistant's `create_reminder`) — this screen is read-mostly.
struct AlarmsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var sync: PhoneAlarmSync
    @ObservedObject private var linkStatus: LinkStatusModel

    init(sync: PhoneAlarmSync, linkStatus: LinkStatusModel) {
        self.sync = sync
        self.linkStatus = linkStatus
    }

    var body: some View {
        NavigationStack {
            List {
                // Permission rows only while something still needs the
                // user's action — once granted they're noise.
                if sync.authorization != "authorized" {
                Section {
                    HStack {
                        Label(authorizationText, systemImage: authorizationIcon)
                        Spacer()
                        if sync.authorization != "authorized" {
                            Button("Allow") { Task { await sync.requestAuthorization() } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    if sync.authorization == "denied" {
                        Text("Enable alarms for Orchestrator in Settings → Orchestrator → Alarms.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("Permission") }
                }

                Section {
                    LinkStatusRow(status: linkStatus.status, security: linkStatus.security,
                                  overTailnet: linkStatus.overTailnet)
                } header: { Text("Mac") } footer: {
                    Text("Reminders reach this iPhone straight from your Mac while both are on the same Wi-Fi, or anywhere with Away from home: when the app is open, and when iOS lets it refresh in the background. Alarms ring with the standard alarm sound until stopped, even if the Mac is off.")
                }

                Section {
                    if sync.alarms.isEmpty {
                        Text("No upcoming reminders. Ask the assistant on your Mac to set one — it will ring here like a Clock alarm.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(ReminderGroup.group(sync.alarms)) { group in
                        ReminderGroupRow(group: group)
                    }
                } header: { Text("Upcoming") } footer: {
                    if let s = sync.lastSync {
                        let suffix = sync.lastError.map { " · \($0)" } ?? ""
                        Text("Synced \(s.formatted(.relative(presentation: .named)))\(suffix)")
                    } else if let e = sync.lastError {
                        Text(e)
                    }
                }
            }
            .navigationTitle("Reminders")
            .toolbar {
                Button { Task { await sync.syncFromMac() } } label: { Image(systemName: "arrow.clockwise") }
            }
            .refreshable {
                if await appState.link.connected {
                    await sync.syncFromMac()
                } else {
                    await appState.link.reconnectNow()
                }
            }
        }
    }

    private var authorizationText: String {
        switch sync.authorization {
        case "authorized": return "Alarms allowed"
        case "denied": return "Alarms denied"
        default: return "Alarm permission needed"
        }
    }

    private var authorizationIcon: String {
        sync.authorization == "authorized" ? "alarm.fill" : "alarm.waves.left.and.right"
    }
}


/// One reminder as the phone sees it: its alarms (triggers) share a
/// `group_id`. Alarms without grouping stand alone.
struct ReminderGroup: Identifiable {
    let id: String
    let title: String
    let due: Date?
    let note: String?
    let triggers: [PhoneAlarm]

    static func group(_ alarms: [PhoneAlarm]) -> [ReminderGroup] {
        var order: [String] = []
        var byKey: [String: [PhoneAlarm]] = [:]
        for a in alarms {
            let key = a.groupID.map { "\($0)|\(a.dueAt ?? "")" } ?? a.id
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(a)
        }
        return order.compactMap { key in
            guard let items = byKey[key], let first = items.first else { return nil }
            let triggers = items.sorted { ($0.fireDate ?? .distantFuture) < ($1.fireDate ?? .distantFuture) }
            // The at-due alarm carries the reminder's own note; pre-alerts
            // prefix it with "Due …", so prefer the plain one.
            let note = items.first(where: { $0.lead == 0 })?.note ?? first.note
            return ReminderGroup(id: key, title: first.groupTitle ?? first.title,
                                 due: first.dueDate ?? triggers.last?.fireDate, note: note, triggers: triggers)
        }
        .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }
}

private struct ReminderGroupRow: View {
    let group: ReminderGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.title).font(.headline)
            if let d = group.due {
                Text(d, format: .dateTime.weekday(.wide).day().month().hour().minute())
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let n = group.note, !n.isEmpty, group.triggers.contains(where: { $0.lead == 0 }) || group.triggers.count == 1 {
                Text(n).font(.footnote).foregroundStyle(.secondary)
            }
            if group.triggers.count > 1 || group.triggers.first?.lead != nil {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group.triggers) { t in
                        HStack(spacing: 6) {
                            Image(systemName: "bell.fill").font(.caption2).foregroundStyle(.orange)
                            Text(Self.leadLabel(t.lead))
                            Spacer()
                            if let f = t.fireDate {
                                Text(f, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
    }

    static func leadLabel(_ lead: Int?) -> String {
        guard let s = lead, s > 0 else { return "At time of reminder" }
        func plural(_ n: Int, _ u: String) -> String { "\(n) \(u)\(n == 1 ? "" : "s") before" }
        if s % 604_800 == 0 { return plural(s / 604_800, "week") }
        if s % 86_400 == 0 { return plural(s / 86_400, "day") }
        if s % 3_600 == 0 { return plural(s / 3_600, "hour") }
        return "\(s / 60) min before"
    }
}

/// Where the link to the Mac stands.
struct LinkStatusRow: View {
    let status: LinkStatus
    var security: LinkSecurity? = nil
    var overTailnet = false

    var body: some View {
        switch status {
        case .online(let mac):
            VStack(alignment: .leading, spacing: 4) {
                Label(overTailnet ? "Connected to \(mac) over Tailscale" : "Connected to \(mac)",
                      systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if security == .legacy {
                    Text("Without forward secrecy: update Orchestrator on the Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .connecting:
            HStack { ProgressView(); Text("Looking for your Mac…") }
        case .offline:
            Label("Not connected — syncs on the Mac's Wi-Fi, or anywhere with Away from Home", systemImage: "wifi.slash")
                .foregroundStyle(.secondary)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .unpaired:
            Label("Not paired", systemImage: "link.badge.plus").foregroundStyle(.secondary)
        }
    }
}
