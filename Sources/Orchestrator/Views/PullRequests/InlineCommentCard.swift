import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI
import OrchestratorPullRequests
import OrchestratorSyntax

/// Board 3's per-finding card: include checkbox, severity, title,
/// `path:line`, the anchored diff lines greyed, the editable comment with
/// its "reviewer's text" / "edited by you" pill and restore, and "general
/// comment" when GitHub cannot anchor it. Unincluded findings collapse to
/// their head row.
struct InlineCommentCard: View {
    let finding: Finding
    /// The diff lines around the anchor (from the review's `FileDiff`).
    let anchoredLines: [FileDiff.Line]
    let isGeneral: Bool
    let setIncluded: (Bool) -> Void
    let setEditedBody: (String?) -> Void

    /// Local buffer so each keystroke doesn't round-trip the store; it is
    /// committed when focus leaves or the text settles.
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var edited: Bool { finding.editedBody != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            head
            if finding.included {
                if !anchoredLines.isEmpty {
                    anchor
                }
                TextEditor(text: $draft)
                    .scaledFont(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(AppShellTokens.paddingS)
                    .frame(minHeight: 64, maxHeight: 180)
                    .background(
                        RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                            .fill(Color.black.opacity(0.25))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                            .stroke(editing ? Color.accentColor.opacity(0.6) : AppShellTokens.cardStroke, lineWidth: 1)
                    )
                    .focused($editing)
                    // Every keystroke is saved: on macOS a click on a button
                    // (Copy, Preview, Post) does not take focus from a text
                    // view, so a blur-only commit left the last edit unsaved.
                    .onChange(of: draft) { _, _ in if editing { commit() } }
                    .onChange(of: editing) { _, focused in if !focused { commit() } }
                HStack(spacing: AppShellTokens.paddingM) {
                    if edited {
                        Chip(label: "edited by you", color: GitColors.modified, size: .compact)
                        Button("restore") {
                            draft = finding.body
                            setEditedBody(nil)
                        }
                        .buttonStyle(.link)
                        .scaledFont(.system(size: 10))
                    } else {
                        Chip(label: finding.origin == .byOperator ? "your text" : "reviewer's text", color: .secondary, size: .compact)
                    }
                    if isGeneral {
                        Chip(label: "general comment", color: .secondary, size: .compact)
                            .help(finding.path == nil ? "No file: posts as a plain review comment" : "Not in the diff: posts as a plain review comment quoting the path")
                    }
                    if let evidence = finding.evidence, !evidence.isEmpty {
                        Text("evidence: \(evidence)")
                            .scaledFont(.system(size: 10))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(1)
                            .help(evidence)
                    }
                    Spacer()
                }
            }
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
        .opacity(finding.included ? 1 : 0.6)
        .onAppear { draft = finding.postedBody }
        .onChange(of: finding.postedBody) { _, new in
            if !editing { draft = new }
        }
    }

    private var head: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Toggle("Include", isOn: Binding(get: { finding.included }, set: setIncluded))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)
            Chip(label: PullRequestFormatting.severityLabel(finding.severity), color: PullRequestFormatting.severityColor(finding.severity), size: .compact)
            Text(finding.title)
                .scaledFont(.system(size: 12, weight: .semibold))
                .lineLimit(2)
            if finding.origin == .discussion {
                Chip(label: "from discussion", color: .blue, size: .compact)
            }
            if isGeneral, finding.path != nil {
                Chip(label: "outside the diff", color: .secondary, size: .compact)
            }
            Spacer()
            MonoText(finding.location.map { ($0 as NSString).lastPathComponent } ?? "PR description", size: 10)
                .help(finding.location ?? "")
        }
    }

    private var anchor: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(anchoredLines.enumerated()), id: \.offset) { _, line in
                let isAnchor = line.newNumber == finding.line
                HStack(spacing: 6) {
                    Text(isAnchor ? "▸" : " ")
                        .foregroundStyle(GitColors.modified)
                    Text(line.newNumber.map(String.init) ?? "")
                        .frame(width: 34, alignment: .trailing)
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                    Text(line.kind == .added ? "+" : (line.kind == .removed ? "−" : " "))
                        .foregroundStyle(line.kind == .added ? GitColors.added : (line.kind == .removed ? GitColors.deleted : .clear))
                    Text(line.text.isEmpty ? " " : line.text)
                        .foregroundStyle(isAnchor ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .scaledFont(.system(size: 10.5, design: .monospaced))
                .padding(.vertical, 1)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(Color.black.opacity(0.3))
        )
    }

    private func commit() {
        let text = draft
        if text == finding.body {
            if finding.editedBody != nil { setEditedBody(nil) }
        } else if text != finding.postedBody {
            setEditedBody(text)
        }
    }
}

/// The three head lines around a finding's anchor, from its file's diff.
func anchoredDiffLines(for finding: Finding, in layout: DiffLayout?) -> [FileDiff.Line] {
    guard let layout, let line = finding.line else { return [] }
    return layout.lines(newRange: max(1, line - 1)...(line + 1))
}

#Preview("Inline comments") {
    let layout = DiffLayout(diff: PullRequestsMockData.diff)
    ScrollView {
        VStack(spacing: 10) {
            InlineCommentCard(finding: PullRequestsMockData.findings[0], anchoredLines: anchoredDiffLines(for: PullRequestsMockData.findings[0], in: layout), isGeneral: false, setIncluded: { _ in }, setEditedBody: { _ in })
            InlineCommentCard(finding: PullRequestsMockData.findings[1], anchoredLines: anchoredDiffLines(for: PullRequestsMockData.findings[1], in: layout), isGeneral: false, setIncluded: { _ in }, setEditedBody: { _ in })
            InlineCommentCard(finding: PullRequestsMockData.findings[2], anchoredLines: [], isGeneral: true, setIncluded: { _ in }, setEditedBody: { _ in })
            InlineCommentCard(finding: PullRequestsMockData.findings[6], anchoredLines: [], isGeneral: false, setIncluded: { _ in }, setEditedBody: { _ in })
        }
        .padding()
    }
    .frame(width: 640, height: 800)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
