import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// "Preview as GitHub shows it": the review's Markdown rendered with the
/// app's `MarkdownPreview` (same renderer as the file viewer). Hoisted on
/// the screen through `PullRequestsUIState.markdownPreview`.
struct MarkdownPreviewSheet: View {
    let target: MarkdownPreviewTarget
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(target.title)
                    .scaledFont(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Close", action: onDone).keyboardShortcut(.cancelAction)
            }
            .padding(AppShellTokens.paddingL)
            Divider()
            MarkdownPreview(markdown: target.markdown)
                .background(AppShellTokens.contentBackground, in: Rectangle())
        }
        .frame(width: 720, height: 640)
    }
}

#Preview("Markdown preview") {
    MarkdownPreviewSheet(
        target: MarkdownPreviewTarget(
            title: "Review of #198",
            markdown: ReviewMarkdown.render(review: PullRequestsMockData.review, findings: PullRequestsMockData.findings,
                                            changedPaths: Set(PullRequestsMockData.files.map(\.path)))),
        onDone: {})
}
