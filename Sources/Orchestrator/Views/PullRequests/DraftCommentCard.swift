import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// The selected finding's draft inline comment under its anchor line.
struct DraftCommentCard: View {
    let finding: Finding
    let editInCompose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppShellTokens.paddingM) {
                Chip(label: PullRequestFormatting.severityLabel(finding.severity), color: PullRequestFormatting.severityColor(finding.severity), size: .compact)
                Text("Draft inline comment · line \(finding.line ?? 0)")
                    .scaledFont(.system(size: 11, weight: .semibold))
                if finding.editedBody != nil {
                    Chip(label: "edited by you", color: GitColors.modified, size: .compact)
                }
                Spacer()
                Button("Edit text in Compose →", action: editInCompose)
                    .buttonStyle(.link)
                    .scaledFont(.system(size: 10))
            }
            Text(finding.postedBody)
                .scaledFont(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(AppShellTokens.paddingL)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(AppShellTokens.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(AppShellTokens.cardStroke, lineWidth: 1)
        )
    }
}
