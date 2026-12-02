import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The findings table: severity · package · CVE · where · installed → fixed
/// · actions, filtered and ordered by severity (the project's own choice,
/// `ProjectWorkspaceUI.securitySeverities` / `securitySort`). Selecting a
/// row expands its field report under it. A flat `LazyVStack`: each row,
/// then its report when expanded.
struct ProjectSecurityFindingsTable: View {
    let model: ProjectSecurityModel
    @ObservedObject var workspace: ProjectWorkspaceUI
    let actions: SecurityActions
    let projectName: String

    private var rows: [ProjectFindingRow] {
        SeverityOrdering.arrange(model.findings, buckets: workspace.securitySeverities, sort: workspace.securitySort,
                                 keep: workspace.selectedSecurityFindingID, key: \.ordering)
    }

    var body: some View {
        let rows = self.rows
        VStack(spacing: 0) {
            if !model.findings.isEmpty {
                SeverityFilterBar(buckets: $workspace.securitySeverities, sort: $workspace.securitySort,
                                  counts: SeverityOrdering.counts(model.findings.map(\.severity)))
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, AppShellTokens.paddingS)
                    .overlay(alignment: .bottom) { Divider().opacity(0.5) }
            }
            ProjectFindingColumnHeader(sort: $workspace.securitySort)
            if model.findings.isEmpty {
                EmptyState(icon: "checkmark.shield", iconSize: 36, iconColor: Color.green.opacity(0.7),
                           title: "No open findings", message: "Nothing in the main branch's dependencies matches a known vulnerability.") {}
                    .padding(.vertical, AppShellTokens.paddingXL)
            } else if rows.isEmpty {
                EmptyState(icon: "line.3.horizontal.decrease.circle", iconSize: 32, iconColor: .secondary,
                           title: "No findings at this severity", message: "\(model.findings.count) findings are hidden by the severity filter.") {
                    Button("Show all") { workspace.securitySeverities = [] }.controlSize(.small)
                }
                .padding(.vertical, AppShellTokens.paddingXL)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        ProjectFindingRowView(
                            row: row, isSelected: workspace.selectedSecurityFindingID == row.id,
                            projectName: projectName, actions: actions,
                            select: {
                                workspace.selectedSecurityFindingID = row.id
                                workspace.expandedSecurityReportID = workspace.expandedSecurityReportID == row.id ? nil : row.id
                            })
                        if workspace.expandedSecurityReportID == row.id, let cve = row.finding.cveID {
                            FieldReportCard(cveID: cve, state: row.fieldReport, actions: actions)
                                .padding(.horizontal, AppShellTokens.paddingL)
                                .padding(.bottom, AppShellTokens.paddingM)
                        }
                    }
                }
            }
            if model.findings.contains(where: { $0.finding.ecosystem == .go }) {
                Text("Go reachability (govulncheck) is not run; other ecosystems show the dependency path only.")
                    .scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, AppShellTokens.paddingS)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

enum ProjectFindingColumns {
    static let severity: CGFloat = 118
    static let whereCol: CGFloat = 200
    static let versions: CGFloat = 190
    static let actions: CGFloat = 230
    static let gap: CGFloat = 12
}

/// Column titles; clicking Severity sorts by it (again: flips the order).
struct ProjectFindingColumnHeader: View {
    @Binding var sort: SeveritySort

    var body: some View {
        HStack(spacing: ProjectFindingColumns.gap) {
            Button {
                sort = sort == .severityDescending ? .severityAscending : .severityDescending
            } label: {
                HStack(spacing: 3) {
                    SectionLabel("Severity")
                    if sort == .severityDescending || sort == .severityAscending {
                        Image(systemName: sort == .severityDescending ? "chevron.down" : "chevron.up")
                            .scaledFont(.system(size: 8, weight: .bold)).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Sort by severity")
            .frame(width: ProjectFindingColumns.severity, alignment: .leading)
            SectionLabel("Package · CVE").frame(maxWidth: .infinity, alignment: .leading)
            SectionLabel("Where").frame(width: ProjectFindingColumns.whereCol, alignment: .leading)
            SectionLabel("Installed → fixed").frame(width: ProjectFindingColumns.versions, alignment: .leading)
            Color.clear.frame(width: ProjectFindingColumns.actions, height: 1)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// One finding row.
struct ProjectFindingRowView: View {
    let row: ProjectFindingRow
    let isSelected: Bool
    let projectName: String
    let actions: SecurityActions
    let select: () -> Void
    @State private var hovering = false

    private var f: Finding { row.finding }

    var body: some View {
        HStack(alignment: .top, spacing: ProjectFindingColumns.gap) {
            VStack(alignment: .leading, spacing: 4) {
                SeverityPill(severity: row.severity, score: row.cve?.cvssScore)
                if row.isKEV { KEVPill(size: .compact) }
                if f.possible { PossibleMatchPill() }
            }
            .frame(width: ProjectFindingColumns.severity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.package).scaledFont(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(row.cveLine).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(2)
                if f.status == .mitigated, let note = f.mitigation {
                    Text("Mitigated: \(note)")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(SecurityColors.mitigated)
                        .lineLimit(isSelected ? nil : 2)
                        .help(note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                MonoText(f.source, size: 11, color: .primary)
                Text(whereLine).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(2)
            }
            .frame(width: ProjectFindingColumns.whereCol, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let fixed = f.fixed {
                    HStack(spacing: 4) {
                        MonoText(f.installed, size: 11, color: .secondary)
                        Text("→").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                        MonoText(fixed, size: 11, color: .primary)
                    }
                    Text("from \(f.fixSource.label)").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                } else {
                    Text("No fix published").scaledFont(.system(size: 11, weight: .medium)).foregroundStyle(SecurityColors.noFix)
                    Text("re-checked \(SecurityFormatting.ago(row.fixRecheckedAt)) · CNA, OSV, GHSA")
                        .scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                }
            }
            .frame(width: ProjectFindingColumns.versions, alignment: .leading)
            HStack(spacing: AppShellTokens.paddingS) {
                SecurityFindingActions(findingID: f.id, status: f.status, agentSessionID: f.agentSessionID, noFix: f.noFix,
                                       isThisMac: false, finding: f, actions: actions,
                                       ignore: { actions.ignore(SecurityIgnoreTarget(findingID: f.id, title: "\(f.package) \(f.installed) · \(f.cveID ?? f.vulnID)", projectName: projectName)) })
                if f.status == .open, f.cveID != nil, case .none = row.fieldReport {
                    Button("Field report") { if let cve = f.cveID { actions.fieldReport(cve, false) } }.controlSize(.small)
                }
            }
            .frame(width: ProjectFindingColumns.actions, alignment: .leading)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(isSelected ? Color.accentColor.opacity(0.12) : hovering ? Color.primary.opacity(0.04) : Color.clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.35) }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
    }

    private var whereLine: String {
        var parts: [String] = []
        if let dep = f.depPath, !dep.isEmpty { parts.append(dep) } else { parts.append(f.direct ? "direct" : "transitive") }
        if !row.resolvedIn.isEmpty { parts.append("resolved on \(row.resolvedIn.joined(separator: ", "))") }
        return parts.joined(separator: " · ")
    }
}

#Preview("Findings table") {
    ProjectSecurityFindingsTable(model: SecurityMockData.projectItem, workspace: ProjectWorkspaceUI(), actions: .noop, projectName: "ringshadow")
        .padding()
        .frame(width: 1000)
        .background(AppShellTokens.contentBackground, in: Rectangle())
}
