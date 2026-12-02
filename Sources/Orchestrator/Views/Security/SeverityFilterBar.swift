import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// A severity band for filtering: the four CVSS bands plus "no score"
/// (nobody scored the CVE, or an advisory without one).
enum SeverityBucket: Int, CaseIterable, Hashable, Identifiable, Sendable {
    case critical, high, medium, low, unscored

    init(_ severity: Severity?) {
        switch severity {
        case .critical: self = .critical
        case .high: self = .high
        case .medium: self = .medium
        case .low: self = .low
        case .none?, nil: self = .unscored
        }
    }

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .critical: return "Critical"
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        case .unscored: return "No score"
        }
    }

    var color: Color {
        switch self {
        case .critical: return SecurityColors.severity(.critical)
        case .high: return SecurityColors.severity(.high)
        case .medium: return SecurityColors.severity(.medium)
        case .low: return SecurityColors.severity(.low)
        case .unscored: return .secondary
        }
    }
}

/// How a findings / vulnerability list is ordered.
enum SeveritySort: String, CaseIterable, Identifiable, Sendable {
    /// Critical first; within a band KEV first, then the higher CVSS score.
    case severityDescending
    case severityAscending
    case newest
    case package

    var id: String { rawValue }

    var label: String {
        switch self {
        case .severityDescending: return "Severity: highest first"
        case .severityAscending: return "Severity: lowest first"
        case .newest: return "Newest first"
        case .package: return "Package"
        }
    }

    var shortLabel: String {
        switch self {
        case .severityDescending: return "highest severity first"
        case .severityAscending: return "lowest severity first"
        case .newest: return "newest first"
        case .package: return "by package"
        }
    }
}

/// The ordering both lists share. "No score" sorts below Low (it is
/// unknown, not mild; alerts treat it as High, the list doesn't guess).
enum SeverityOrdering {
    struct Key {
        var severity: Severity?
        var score: Double?
        var isKEV: Bool
        var date: Date
        var package: String
        var id: String
    }

    static func rank(_ severity: Severity?) -> Int {
        guard let severity, severity != .none else { return -1 }
        return severity.rawValue
    }

    /// `a` comes before `b` under `sort`.
    static func precedes(_ a: Key, _ b: Key, by sort: SeveritySort) -> Bool {
        switch sort {
        case .severityDescending, .severityAscending:
            let ra = rank(a.severity), rb = rank(b.severity)
            if ra != rb { return sort == .severityDescending ? ra > rb : ra < rb }
            if a.isKEV != b.isKEV { return a.isKEV }
            let sa = a.score ?? -1, sb = b.score ?? -1
            if sa != sb { return sort == .severityDescending ? sa > sb : sa < sb }
            if a.date != b.date { return a.date > b.date }
        case .newest:
            if a.date != b.date { return a.date > b.date }
        case .package:
            let pa = a.package.lowercased(), pb = b.package.lowercased()
            if pa != pb { return pa < pb }
            let ra = rank(a.severity), rb = rank(b.severity)
            if ra != rb { return ra > rb }
        }
        return a.id < b.id
    }

    /// Rows in `buckets` (all when empty), ordered by `sort`. The selected
    /// row always stays (a filter that hides the selection widens for it).
    static func arrange<Row>(_ rows: [Row], buckets: Set<SeverityBucket>, sort: SeveritySort, keep selectedID: String?,
                             key: (Row) -> Key) -> [Row] {
        let keyed = rows.map { (row: $0, key: key($0)) }
        return keyed
            .filter { buckets.isEmpty || buckets.contains(SeverityBucket($0.key.severity)) || $0.key.id == selectedID }
            .sorted { precedes($0.key, $1.key, by: sort) }
            .map(\.row)
    }

    static func counts(_ severities: [Severity?]) -> [SeverityBucket: Int] {
        var out: [SeverityBucket: Int] = [:]
        for s in severities { out[SeverityBucket(s), default: 0] += 1 }
        return out
    }
}

/// "Critical 3 · High 12 · Medium 40 · Low 8 · No score 2", each a toggle
/// (none on = all shown), "All" to clear, and the sort menu.
struct SeverityFilterBar: View {
    @Binding var buckets: Set<SeverityBucket>
    @Binding var sort: SeveritySort
    let counts: [SeverityBucket: Int]

    var body: some View {
        // The severity toggles sit over the list (content): platters, the
        // ones on lifted; the sort menu is a glass button. Not one glass
        // capsule: squeezed in a narrow list its labels wrapped and the
        // capsule turned into a blob.
        HStack(spacing: AppShellTokens.paddingS) {
            // Scrolls sideways in a narrow list instead of widening the
            // tab past the window (every tab shares one ZStack).
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    chip(label: "All", count: counts.values.reduce(0, +), color: .accentColor, on: buckets.isEmpty) {
                        buckets = []
                    }
                    ForEach(SeverityBucket.allCases) { bucket in
                        let count = counts[bucket] ?? 0
                        if count > 0 || buckets.contains(bucket) {
                            chip(label: bucket.label, count: count, color: bucket.color, on: buckets.contains(bucket)) {
                                if buckets.contains(bucket) { buckets.remove(bucket) } else { buckets.insert(bucket) }
                            }
                            .help("Show \(bucket.label.lowercased()) findings (⌘-click to show only these)")
                            .simultaneousGesture(TapGesture().modifiers(.command).onEnded { buckets = [bucket] })
                        }
                    }
                }
            }
            Spacer(minLength: AppShellTokens.paddingM)
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(SeveritySort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(sort.label, systemImage: "arrow.up.arrow.down")
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .fixedSize()
            .controlSize(.small)
        }
    }

    /// A label on a lifted platter: the accent as the selected ink, a
    /// severity color deepened for light mode.
    private func ink(_ color: Color) -> Color {
        color == .accentColor ? AppShellTokens.selectedInk : color.asText
    }

    private func chip(label: String, count: Int, color: Color, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label).scaledFont(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text("\(count)").scaledFont(.system(size: 11, weight: .regular).monospacedDigit())
                    .foregroundStyle(on ? ink(color).opacity(0.8) : AppShellTokens.secondaryInk)
            }
            .foregroundStyle(on ? ink(color) : AppShellTokens.secondaryInk)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .segmentHighlight(isSelected: on)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
