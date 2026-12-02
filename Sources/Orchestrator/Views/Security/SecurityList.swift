import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The feed list: a `LazyVStack` over a flat row array. Group by package
/// inserts plain header rows, never nested lists.
struct SecurityList: View {
    let rows: [SecurityListRow]
    let groupByPackage: Bool
    let selectedID: String?
    let select: (String?) -> Void

    private enum Item: Identifiable {
        case header(String)
        case row(SecurityListRow)

        var id: String {
            switch self {
            case .header(let name): return "header:\(name)"
            case .row(let row): return row.id
            }
        }
    }

    private var items: [Item] {
        guard groupByPackage else { return rows.map(Item.row) }
        var out: [Item] = []
        var seen: [String: [SecurityListRow]] = [:]
        var order: [String] = []
        for row in rows {
            let key = row.packageLine.split(separator: "·").dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) }
                ?? row.packageLine
            if seen[key] == nil { order.append(key) }
            seen[key, default: []].append(row)
        }
        for key in order {
            out.append(.header(key))
            out += (seen[key] ?? []).map(Item.row)
        }
        return out
    }

    var body: some View {
        if rows.isEmpty {
            EmptyState(icon: "checkmark.shield", iconSize: 40, iconColor: Color.green.opacity(0.7),
                       title: "Nothing here", message: "No vulnerability matches this view and filter.") {}
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .header(let name):
                            SectionLabel(name)
                                .padding(.horizontal, AppShellTokens.paddingXL)
                                .padding(.top, AppShellTokens.paddingL)
                                .padding(.bottom, AppShellTokens.paddingXS)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .row(let row):
                            SecurityListRowView(row: row, isSelected: row.id == selectedID) { select(row.id) }
                        }
                    }
                }
                .padding(.vertical, AppShellTokens.paddingS)
            }
        }
    }
}

/// One vulnerability: severity + KEV pills, id, title, package + range,
/// project chips, age.
struct SecurityListRowView: View {
    let row: SecurityListRow
    let isSelected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                VStack(alignment: .leading, spacing: 4) {
                    SeverityPill(severity: row.severity, score: row.cvssScore)
                    if row.isKEV { KEVPill(size: .compact) }
                }
                .frame(width: 112, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: AppShellTokens.paddingS) {
                        MonoText(row.id, size: 11, color: isSelected ? .white.opacity(0.85) : .secondary)
                        Text(row.title)
                            .scaledFont(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if row.possible { PossibleMatchPill() }
                        if row.fixing { Chip(label: "agent fixing", color: SecurityColors.fixing, size: .compact) }
                        if row.ignored { Chip(label: "ignored", color: .secondary, style: .outlined, size: .compact) }
                        if row.mitigated { Chip(label: "mitigated", color: SecurityColors.mitigated, size: .compact) }
                    }
                    Text(row.packageLine)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: AppShellTokens.paddingS)
                HStack(spacing: 4) {
                    ForEach(row.projects, id: \.self) { name in
                        Chip(label: name, color: .secondary, style: .outlined, size: .compact)
                    }
                }
                .frame(minWidth: 90, alignment: .trailing)
                Text(SecurityFormatting.age(row.date))
                    .scaledFont(.system(size: 11).monospacedDigit())
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                    .frame(width: 60, alignment: .trailing)
            }
            .padding(.horizontal, AppShellTokens.paddingXL)
            .padding(.vertical, AppShellTokens.paddingM)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.85) : hovering ? Color.primary.opacity(0.05) : Color.clear)
                    .padding(.horizontal, AppShellTokens.paddingM)
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

#Preview("Security list") {
    SecurityList(rows: SecurityMockData.rows, groupByPackage: false, selectedID: SecurityMockData.undici.id, select: { _ in })
        .frame(width: 760, height: 420)
        .background(AppShellTokens.contentBackground, in: Rectangle())
}
