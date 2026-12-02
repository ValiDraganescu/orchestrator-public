import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// What `KnowledgeBase.check` found: the things to fix, then the advice. A finding opens its document.
struct KnowledgeProblemsView: View {
    let snapshot: KnowledgeSnapshot
    let open: (String) -> Void

    private enum Row: Identifiable {
        case title(String, Int)
        case finding(Int, KnowledgeProblem, isWarning: Bool)

        var id: String {
            switch self {
            case .title(let text, _): return "title:" + text
            case .finding(let index, _, let isWarning): return "\(isWarning ? "w" : "p"):\(index)"
            }
        }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        if !snapshot.problems.isEmpty {
            rows.append(.title("To fix", snapshot.problems.count))
            rows += snapshot.problems.enumerated().map { .finding($0.offset, $0.element, isWarning: false) }
        }
        if !snapshot.warnings.isEmpty {
            rows.append(.title("Warnings", snapshot.warnings.count))
            rows += snapshot.warnings.enumerated().map { .finding($0.offset, $0.element, isWarning: true) }
        }
        return rows
    }

    var body: some View {
        let rows = self.rows
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Text("Problems")
                    .scaledFont(.system(size: 17, weight: .semibold))
                Text(summary)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppShellTokens.paddingXL)
            .padding(.vertical, AppShellTokens.paddingL)
            Divider()
            if rows.isEmpty {
                EmptyState(icon: "checkmark.circle", iconSize: 36, iconColor: Color.green.opacity(0.7), title: "Nothing to fix",
                           message: "Every document has its front matter and title, and every link leads somewhere.") {}
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            switch row {
                            case .title(let text, let count):
                                Text("\(text) · \(count)")
                                    .scaledFont(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(AppShellTokens.secondaryInk)
                                    .padding(.horizontal, AppShellTokens.paddingM)
                                    .padding(.top, AppShellTokens.paddingL)
                                    .padding(.bottom, AppShellTokens.paddingXS)
                            case .finding(_, let problem, let isWarning):
                                KnowledgeFindingRow(problem: problem, isWarning: isWarning,
                                                    open: snapshot.slug(of: problem).map { slug in { open(slug) } })
                            }
                        }
                    }
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.bottom, AppShellTokens.paddingXL)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var summary: String {
        let fix = snapshot.problems.count, advice = snapshot.warnings.count
        if fix == 0, advice == 0 { return "\(snapshot.documents.count) documents checked" }
        return "\(fix) to fix · \(advice) warning\(advice == 1 ? "" : "s") · \(snapshot.documents.count) documents checked"
    }
}

private struct KnowledgeFindingRow: View {
    let problem: KnowledgeProblem
    let isWarning: Bool
    /// Opens the document; nil for a finding about `INDEX.md`.
    let open: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button { open?() } label: {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Image(systemName: isWarning ? "info.circle" : "exclamationmark.triangle.fill")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(isWarning ? AppShellTokens.secondaryInk : AppShellTokens.warningDot)
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.file)
                        .scaledFont(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(open == nil ? Color.primary : AppShellTokens.selectedInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(problem.message)
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering && open != nil ? Color.primary.opacity(0.05) : Color.clear,
                        in: RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(open == nil)
        .onHover { hovering = $0 }
        .help(open == nil ? "The app rewrites the index with the next docs commit" : "Open \(problem.file)")
    }
}
