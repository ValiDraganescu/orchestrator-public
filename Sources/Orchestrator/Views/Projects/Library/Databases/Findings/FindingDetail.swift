import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// One finding: the stats, what we saw, where to look, the SQL that checks
/// it (Open in console), where it was seen, Set aside with a reason, and
/// the copy formats with a live preview.
struct FindingDetail: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    @ObservedObject var model: DatabasesPageModel
    let finding: DatabaseFinding
    let connectionName: String
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var asideOpen = false
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    HStack(spacing: 8) {
                        FindingSeverityPill(severity: finding.severity)
                        Text(finding.title).scaledFont(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                    }
                    if !finding.stats.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(Array(finding.stats.enumerated()), id: \.offset) { _, s in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.label).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.secondaryInk)
                                    Text(s.value).scaledFont(.system(size: 13, weight: .semibold).monospacedDigit()).textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(DatabasesStyle.field))
                            }
                        }
                    }
                    section("What we saw", finding.evidence)
                    section("Where to look", finding.direction)
                    if !finding.checkSQL.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Check it yourself").scaledFont(.system(size: 12, weight: .semibold)).foregroundStyle(AppShellTokens.secondaryInk)
                                Spacer()
                                Button("Open in Console") {
                                    workspace.openConsole(title: "check: \(finding.title.prefix(24))", sql: finding.checkSQL, connectionID: finding.connectionID)
                                }
                                .controlSize(.small)
                            }
                            ReadOnlyCodeView(text: finding.checkSQL)
                                .frame(height: min(200, max(60, CGFloat(finding.checkSQL.split(separator: "\n").count) * 19 + 24)))
                                .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium))
                        }
                    }
                    HStack(spacing: 6) {
                        Text("First seen \(DatabasesStyle.relative(finding.firstSeen))")
                        if !finding.seenOn.isEmpty { Text("· seen on \(finding.seenOn.joined(separator: ", "))") }
                        Text("·")
                        Button("Set aside with a reason") { asideOpen = true }
                            .buttonStyle(.plain)
                            .foregroundStyle(DatabasesStyle.link)
                            .solidPopover(isPresented: $asideOpen, arrowEdge: .bottom) { asidePopover }
                    }
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .padding(AppShellTokens.paddingL)
            }
            Divider().opacity(0.4)
            copyPanel
        }
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).scaledFont(.system(size: 12, weight: .semibold)).foregroundStyle(AppShellTokens.secondaryInk)
            Text(text).scaledFont(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var asidePopover: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            Text("Set aside").scaledFont(.headline)
            TextField("Why (e.g. expected: nightly batch)", text: $reason).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { asideOpen = false }
                Button("Set Aside") {
                    store.setFindingAside(finding, reason: reason)
                    asideOpen = false
                    workspace.selectedFindingID = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reason.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(width: 320)
    }

    private var preview: String {
        DatabaseExplorerStore.format(finding, as: model.copyFormat, connectionName: connectionName)
    }

    private var copyPanel: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingM) {
                Text("Copy as").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                Picker("", selection: $model.copyFormat) {
                    ForEach(FindingCopyFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                Spacer()
                Button("Copy") {
                    DatabasesStyle.copy(preview)
                    model.toast = "Copied as \(model.copyFormat.title)"
                }
            }
            .controlSize(.small)
            ReadOnlyCodeView(text: preview, language: model.copyFormat == .markdown || model.copyFormat == .issue ? .markdown : nil, fontSize: 11.5)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium))
        }
        .padding(AppShellTokens.paddingL)
    }
}
