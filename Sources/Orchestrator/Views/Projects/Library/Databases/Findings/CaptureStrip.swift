import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// The capture of the selected connection: running (readings so far,
/// Stop now / Cancel), scheduled, or finished (headline numbers, the
/// hourly bars, new / gone since the previous one). Readiness warnings sit
/// inline with Copy request.
struct CaptureStrip: View {
    let capture: Capture?
    let findings: [DatabaseFinding]
    let readiness: [ReadinessCheck]
    @EnvironmentObject private var store: DatabaseExplorerStore

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            if let capture {
                HStack(alignment: .bottom, spacing: AppShellTokens.paddingL) {
                    if let hourly = capture.summary?.hourly, !hourly.isEmpty {
                        HourlyBars(hourly: hourly)
                    }
                    content(capture)
                }
            } else {
                Text("No capture on this connection yet. New capture ▾ reads Postgres's own counters (pg_stat_statements, table and index stats) over a window; findings come from what ran in it.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            ForEach(readiness.filter { $0.level != .ok }) { check in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: check.level == .blocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(check.level == .blocking ? DatabasesStyle.prod : DatabasesStyle.staging)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(check.title).scaledFont(.system(size: 12, weight: .medium))
                        if let d = check.detail { Text(d).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk) }
                    }
                    Spacer()
                    if let request = check.request {
                        Button("Copy Request") { DatabasesStyle.copy(request) }
                            .controlSize(.small)
                            .help("A message for whoever runs the server, asking for the change")
                    }
                }
            }
        }
        .padding(AppShellTokens.paddingL)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
    }

    @ViewBuilder
    private func content(_ c: Capture) -> some View {
        switch c.status {
        case .running where c.isScheduled:
            HStack(spacing: AppShellTokens.paddingL) {
                Image(systemName: "calendar.badge.clock").foregroundStyle(AppShellTokens.secondaryInk)
                Text("Scheduled · starts \(c.startedAt.formatted(date: .abbreviated, time: .shortened)) · repeats weekly").scaledFont(.callout)
                Spacer()
                Button("Cancel") { store.stopCapture(c.id, analyze: false) }.controlSize(.small)
            }
        case .running:
            let expected = max(1, Int((c.endsAt.timeIntervalSince(c.startedAt) / 3600).rounded(.up)) + 1)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: AppShellTokens.paddingL) {
                    Text("Capturing · \(c.readings) of \(expected) readings").scaledFont(.system(size: 12.5, weight: .semibold))
                    ProgressView(value: Double(min(c.readings, expected)), total: Double(expected))
                        .frame(maxWidth: 220)
                    Spacer()
                    Button("Stop Now") { store.stopCapture(c.id, analyze: true) }
                        .help("Take a final reading and find what it can from the readings so far")
                    Button("Cancel") { store.stopCapture(c.id, analyze: false) }
                }
                .controlSize(.small)
                Text("Until \(c.endsAt.formatted(date: .abbreviated, time: .shortened)). Findings below are from the readings so far and update each hour."
                     + (c.missedReadings > 0 ? " \(c.missedReadings) reading\(c.missedReadings == 1 ? "" : "s") missed (Mac asleep or app closed), covered by the next." : "")
                     + (c.mode == .sampling ? " Sampling pg_stat_activity: keep the app awake." : ""))
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        case .finished, .cancelled, .failed:
            HStack(spacing: AppShellTokens.paddingXL) {
                if let s = c.summary {
                    stat(s.queryShapes.formatted(), "query shapes")
                    stat(Self.compact(Double(s.calls)), "calls")
                    stat(Self.hours(s.totalTimeMs), "database time")
                    stat("\(Int((s.topFiveShare * 100).rounded()))%", "in the top 5 queries")
                    Text(flags(c, s)).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                } else {
                    Text(c.status == .failed ? "Failed: \(c.message ?? "unknown error")" : c.status == .cancelled ? "Cancelled" : "Finished")
                        .scaledFont(.callout)
                        .foregroundStyle(c.status == .failed ? DatabasesStyle.prod : .secondary)
                }
                Spacer()
                let new = findings.filter { $0.captureID == c.id && $0.isNew }.count
                let gone = findings.filter { $0.status == .gone }.count
                Text("\(new) new · \(gone) gone").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).scaledFont(.system(size: 15, weight: .bold).monospacedDigit())
            Text(label).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private func flags(_ c: Capture, _ s: CaptureSummary) -> String {
        var parts = ["\(c.readings) readings"]
        parts.append(s.restarted ? "server restarted" : "no restart")
        if s.statsReset { parts.append("stats reset") }
        if s.evicted > 0 { parts.append("\(s.evicted) evicted") }
        if c.mode == .sampling { parts.append("sampled") }
        return parts.joined(separator: " · ")
    }

    static func compact(_ v: Double) -> String {
        switch v {
        case 1_000_000_000...: return String(format: "%.1fB", v / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", v / 1_000_000)
        case 10_000...: return String(format: "%.0fk", v / 1_000)
        default: return Int(v).formatted()
        }
    }

    static func hours(_ ms: Double) -> String {
        let s = ms / 1000
        if s >= 3600 { return String(format: "%.1f h", s / 3600) }
        if s >= 60 { return String(format: "%.0f min", s / 60) }
        return String(format: "%.1f s", s)
    }
}

/// Database time per hour of the window as mini bars (no reading = a dot).
struct HourlyBars: View {
    let hourly: [Double?]

    var body: some View {
        let top = max(hourly.compactMap { $0 }.max() ?? 1, 0.0001)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(hourly.suffix(48).enumerated()), id: \.offset) { _, v in
                if let v {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(DatabasesStyle.link.opacity(0.75))
                        .frame(width: 5, height: max(2, CGFloat(v / top) * 34))
                } else {
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 3, height: 3)
                }
            }
        }
        .frame(height: 36, alignment: .bottom)
        .help("Database time per hour of the window")
    }
}
