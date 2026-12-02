import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 2's left column: the review's findings grouped Blocking / Should
/// fix / Nit. The checkbox is `included`; the row shows title, `path:line`
/// (with "outside the diff" when the path is not in the PR), and a "from
/// discussion" pill. "+ New finding" opens the hoisted editor.
struct FindingsColumn: View {
    let findings: [Finding]
    let changedPaths: Set<String>
    let selectedID: String?
    let select: (Finding) -> Void
    let setIncluded: (Finding, Bool) -> Void
    let edit: (Finding) -> Void
    let delete: (Finding) -> Void
    let newFinding: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppShellTokens.paddingM) {
                SectionLabel("Findings · \(findings.count)")
                Spacer()
                Button(action: newFinding) {
                    Label("New finding", systemImage: "plus")
                        .scaledFont(.system(size: 11))
                }
                .controlSize(.small)
                .help("File a finding by hand")
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingM)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if findings.isEmpty {
                        Text("No findings yet. The reviewer files them as it reads; you can add your own.")
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(AppShellTokens.paddingL)
                    }
                    ForEach(FindingSeverity.allCases, id: \.self) { severity in
                        let group = findings.filter { $0.severity == severity }
                        if !group.isEmpty {
                            SectionLabel("\(severity.label) · \(group.count)", color: PullRequestFormatting.severityColor(severity))
                                .padding(.horizontal, AppShellTokens.paddingL)
                                .padding(.top, AppShellTokens.paddingL)
                                .padding(.bottom, 2)
                            ForEach(group) { finding in
                                FindingRow(
                                    finding: finding,
                                    outsideDiff: PullRequestFormatting.isGeneralComment(finding, changedPaths: changedPaths) && finding.path != nil,
                                    isSelected: finding.id == selectedID,
                                    select: { select(finding) },
                                    setIncluded: { setIncluded(finding, $0) })
                                .contextMenu {
                                    Button("Edit…") { edit(finding) }
                                    Button(finding.included ? "Keep local (untick)" : "Include in the review") { setIncluded(finding, !finding.included) }
                                    Divider()
                                    Button("Delete", role: .destructive) { delete(finding) }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, AppShellTokens.paddingS)
            }
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }
}

/// One finding: checkbox · title · `path:line` · origin pill.
struct FindingRow: View {
    let finding: Finding
    let outsideDiff: Bool
    let isSelected: Bool
    let select: () -> Void
    let setIncluded: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
            Toggle("Include", isOn: Binding(get: { finding.included }, set: setIncluded))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)
                .help(finding.included ? "Posts with the review" : "Kept local")
            Button(action: select) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(finding.title)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .foregroundStyle(finding.included ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        MonoText(finding.location ?? "PR description", size: 10, color: finding.path == nil ? .secondary : Color.blue.opacity(0.9))
                            .truncationMode(.middle)
                        if outsideDiff {
                            Text("· outside the diff")
                                .scaledFont(.system(size: 10))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                        }
                    }
                    if finding.origin == .discussion {
                        Chip(label: "from discussion", color: .blue, size: .compact)
                    } else if finding.origin == .byOperator {
                        Chip(label: "yours", color: .secondary, size: .compact)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
        )
    }
}

#Preview("Findings") {
    FindingsColumn(
        findings: PullRequestsMockData.findings,
        changedPaths: Set(PullRequestsMockData.files.map(\.path)),
        selectedID: "f2",
        select: { _ in }, setIncluded: { _, _ in }, edit: { _ in }, delete: { _ in }, newFinding: {})
    .frame(width: 300, height: 700)
}
