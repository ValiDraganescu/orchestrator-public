import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// One knowledge document: its title, area and summary in a header (with what the check says
/// about it), then the body rendered with its dead links struck through and Linked from under it.
struct KnowledgeDocumentView: View {
    let document: KnowledgeDocument
    let snapshot: KnowledgeSnapshot
    /// The document's `orc-docs` URL: what its relative links resolve against.
    let pageURL: URL
    let file: URL
    let revision: Int
    let anchor: String?
    let onOpen: (DocsLink) -> Void

    private var findings: [(problem: KnowledgeProblem, isWarning: Bool)] {
        let name = document.slug + ".md"
        return snapshot.problems.filter { $0.file == name }.map { ($0, false) }
            + snapshot.warnings.filter { $0.file == name }.map { ($0, true) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            DocsMarkdownView(markdown: snapshot.pageMarkdown(of: document), base: pageURL, revision: revision, anchor: anchor,
                             stripsFrontMatter: false, onOpen: onOpen)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Text(KnowledgeSnapshot.label(document))
                    .scaledFont(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Chip(label: KnowledgeSnapshot.area(of: document), color: .secondary, size: .large)
                    .fixedSize()
                Spacer(minLength: AppShellTokens.paddingM)
                DocsOpenFileButton(file: file)
                    .fixedSize()
            }
            if !document.summary.isEmpty {
                Text(document.summary)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: AppShellTokens.paddingS) {
                Text("knowledge/\(document.slug).md")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("· linked from \(document.linkedFrom.count) · links to \(document.linksTo.count)")
                    .lineLimit(1)
                    .fixedSize()
            }
            .scaledFont(.system(size: 10, design: .monospaced))
            .foregroundStyle(AppShellTokens.tertiaryInk)
            let findings = self.findings
            if !findings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                        HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingS) {
                            Image(systemName: finding.isWarning ? "info.circle" : "exclamationmark.triangle.fill")
                                .scaledFont(.system(size: 10))
                                .foregroundStyle(finding.isWarning ? AppShellTokens.secondaryInk : AppShellTokens.warningDot)
                            Text(finding.problem.message)
                                .scaledFont(.system(size: 11))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingM)
                .padding(.vertical, AppShellTokens.paddingS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppShellTokens.warningDot.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
