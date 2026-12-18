import SwiftUI
import OrchestratorUI
import OrchestratorSecurity

/// Colours and labels the Security views share. Severity is always shown as
/// text in a pill (never hue alone); KEV is its own pill.
enum SecurityColors {
    static func severity(_ severity: Severity?) -> Color {
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium: return .yellow
        case .low: return .teal
        case .none?: return .gray
        case nil: return .secondary
        }
    }

    static let kev = Color.red
    static let fixing = Color.accentColor
    static let noFix = Color.orange
    static let mitigated = Color.teal
}

/// "CRITICAL 9.8" / "HIGH" / "NO SCORE".
struct SeverityPill: View {
    let severity: Severity?
    var score: Double? = nil
    var size: ChipSize = .regular

    var body: some View {
        Chip(label: label, color: SecurityColors.severity(severity), size: size)
            .help(help)
    }

    private var label: String {
        guard let severity else { return "NO SCORE" }
        var text = severity.label.uppercased()
        if let score { text += String(format: " %.1f", score) }
        return text
    }

    private var help: String {
        guard let severity else { return "Nobody has scored this CVE yet (treated as High for alerts)" }
        return score.map { "CVSS \(String(format: "%.1f", $0)) · \(severity.label)" } ?? severity.label
    }
}

/// "KEV" / "KEV · due Nov 11".
struct KEVPill: View {
    var dueAt: Date? = nil
    var size: ChipSize = .regular

    var body: some View {
        Chip(label: dueAt.map { "KEV · due \(SecurityFormatting.shortDate($0))" } ?? "KEV",
             color: SecurityColors.kev, icon: "flame.fill", style: .solid, size: size)
            .help("In CISA's Known Exploited Vulnerabilities catalog")
    }
}

/// "EPSS 62% · 98th pct".
struct EPSSPill: View {
    let epss: Double
    let percentile: Double?

    var body: some View {
        Chip(label: label, color: .purple, style: .outlined)
            .help("Probability of exploitation in the next 30 days (FIRST EPSS)")
    }

    private var label: String {
        var text = "EPSS \(Int((epss * 100).rounded()))%"
        if let percentile { text += " · \(SecurityFormatting.ordinal(Int((percentile * 100).rounded()))) pct" }
        return text
    }
}

/// "SSVC: active · automatable".
struct SSVCPill: View {
    let exploitation: String?
    let automatable: String?

    var body: some View {
        if exploitation != nil || automatable != nil {
            Chip(label: label, color: .secondary, style: .outlined)
                .help("CISA's SSVC decision points from the ADP container")
        }
    }

    private var label: String {
        var parts = ["SSVC:"]
        if let exploitation { parts.append(exploitation) }
        if automatable == "yes" { parts.append("· automatable") }
        return parts.joined(separator: " ")
    }
}

/// "possible match" for a name-only hit.
struct PossibleMatchPill: View {
    var body: some View {
        Chip(label: "possible match", color: .secondary, style: .outlined, size: .compact)
            .help("Matched by package name only: the record states no usable version range")
    }
}

/// The badge on the ribbon's Security icon, a starred chip or a picker row: `KEV`, else the
/// open count, coloured by the worst severity. Nothing when clean.
struct SecurityBadgePill: View {
    let summary: SecuritySummary
    var size: ChipSize = .compact

    var body: some View {
        if let text = summary.badgeText {
            Chip(label: text,
                 color: summary.kev > 0 ? SecurityColors.kev : SecurityColors.severity(summary.worstSeverity),
                 style: summary.kev > 0 ? .solid : .filled, size: size)
                .help(help)
        }
    }

    private var help: String {
        var parts = ["\(summary.open) open finding\(summary.open == 1 ? "" : "s")"]
        if summary.kev > 0 { parts.append("\(summary.kev) known exploited") }
        if let worst = summary.worstSeverity { parts.append("worst: \(worst.label)") }
        if summary.fixing > 0 { parts.append("\(summary.fixing) with an agent on it") }
        if summary.noFix > 0 { parts.append("\(summary.noFix) with no fix") }
        if summary.mitigated > 0 { parts.append("\(summary.mitigated) mitigated in code") }
        return parts.joined(separator: " · ")
    }
}

enum SecurityFormatting {
    /// "6 min", "3 h", "yesterday", "Oct 3".
    static func age(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h" }
        if seconds < 2 * 86_400 { return "yesterday" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400)) d" }
        return shortDate(date)
    }

    /// "2 min ago", "today", "never".
    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 {
            let h = Int(seconds / 3600), m = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
            return m > 0 ? "\(h) h \(m) min ago" : "\(h) h ago"
        }
        if Calendar.current.isDateInToday(date) { return "today" }
        if Calendar.current.isDateInYesterday(date) { return "yesterday" }
        return "\(Int(seconds / 86_400)) d ago"
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "08:12" for the timeline.
    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
    }

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch n % 100 {
        case 11, 12, 13: suffix = "th"
        default:
            switch n % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(n)\(suffix)"
    }

    static func usd(_ amount: Double) -> String { String(format: "$%.2f", amount) }

    static func count(_ n: Int) -> String { n.formatted(.number.grouping(.automatic)) }
}
