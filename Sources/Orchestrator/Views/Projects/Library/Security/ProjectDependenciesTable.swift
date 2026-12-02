import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The Dependencies view: every inventory row of the checkout, direct ones
/// first, with its lockfile, path and open finding count. A flat
/// `LazyVStack` with a filter on top.
struct ProjectDependenciesTable: View {
    let rows: [ProjectDependencyRow]
    @State private var filter = ""

    private var filtered: [ProjectDependencyRow] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.item.name.lowercased().contains(q) || $0.item.source.lowercased().contains(q) || $0.item.version.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppShellTokens.paddingM) {
                SearchBar(placeholder: "Filter packages\u{2026}", text: $filter)
                    .frame(maxWidth: 320)
                Spacer()
                Text("\(SecurityFormatting.count(filtered.count)) of \(SecurityFormatting.count(rows.count))")
                    .scaledFont(.system(size: 11).monospacedDigit()).foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingS)
            HStack(spacing: AppShellTokens.paddingL) {
                SectionLabel("Package").frame(maxWidth: .infinity, alignment: .leading)
                SectionLabel("Version").frame(width: 120, alignment: .leading)
                SectionLabel("Ecosystem").frame(width: 90, alignment: .leading)
                SectionLabel("Lockfile · path").frame(width: 280, alignment: .leading)
                SectionLabel("Findings").frame(width: 70, alignment: .trailing)
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingS)
            .overlay(alignment: .bottom) { Divider() }
            if rows.isEmpty {
                EmptyState(icon: "shippingbox", iconSize: 36, iconColor: Color.secondary.opacity(0.5),
                           title: "No dependencies read", message: "The scan found no lockfile in this checkout.") {}
                    .padding(.vertical, AppShellTokens.paddingXL)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { row in
                        ProjectDependencyRowView(row: row)
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

private struct ProjectDependencyRowView: View {
    let row: ProjectDependencyRow

    var body: some View {
        let item = row.item
        HStack(spacing: AppShellTokens.paddingL) {
            HStack(spacing: AppShellTokens.paddingS) {
                Text(item.name).scaledFont(.system(size: 12, weight: item.direct ? .semibold : .regular)).lineLimit(1)
                if item.direct { Chip(label: "direct", color: .secondary, style: .outlined, size: .compact) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MonoText(item.version, size: 11, color: .primary).frame(width: 120, alignment: .leading)
            Text(item.ecosystem.rawValue).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                MonoText(item.source, size: 11, color: .secondary)
                if let dep = item.depPath, !dep.isEmpty {
                    Text(dep).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
                }
            }
            .frame(width: 280, alignment: .leading)
            Group {
                if row.openFindings > 0 {
                    Chip(label: "\(row.openFindings)", color: SecurityColors.noFix, size: .compact)
                } else {
                    Text("—").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Divider().opacity(0.25) }
    }
}

#Preview("Dependencies") {
    ProjectDependenciesTable(rows: SecurityMockData.projectItem.dependencies)
        .padding()
        .frame(width: 900)
        .background(AppShellTokens.contentBackground, in: Rectangle())
}
