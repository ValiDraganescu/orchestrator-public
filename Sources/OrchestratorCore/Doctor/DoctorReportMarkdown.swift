import Foundation

/// The report as a Markdown document: the summary line, then one table per
/// group. What "Copy report" in Settings → Doctor puts on the clipboard,
/// so it pastes into an issue, a chat or a Claude terminal as is.
public enum DoctorReportMarkdown {
    public static func render(_ report: DoctorReport, now: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter().string(from: report.ranAt)
        let seconds = String(format: "%.1fs", Double(report.durationMs) / 1000)
        var lines: [String] = []
        lines.append("# Orchestrator doctor · \(stamp) · \(seconds)")
        lines.append("")
        let s = report.summary
        lines.append("\(s.ok) ok · \(s.attention) attention · \(s.missing) missing · \(s.off) off")
        lines.append("")
        lines.append(report.message)
        for group in groups(of: report) {
            lines.append("")
            lines.append("## \(group.name)")
            lines.append("")
            lines.append("| Status | Check | Detail | Impact | Fix |")
            lines.append("|---|---|---|---|---|")
            for r in group.checks {
                lines.append("| \(r.status.rawValue) | \(cell(r.name)) | \(cell(r.detail)) | \(cell(r.impact ?? "")) | \(cell(r.fix ?? "")) |")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public struct Group {
        public var name: String
        public var checks: [DoctorCheckResult]
    }

    /// Groups in first-seen order, so the pane and the markdown agree.
    public static func groups(of report: DoctorReport) -> [Group] {
        var order: [String] = []
        var byName: [String: [DoctorCheckResult]] = [:]
        for r in report.checks {
            if byName[r.group] == nil { order.append(r.group) }
            byName[r.group, default: []].append(r)
        }
        return order.map { Group(name: $0, checks: byName[$0] ?? []) }
    }

    private static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
}
