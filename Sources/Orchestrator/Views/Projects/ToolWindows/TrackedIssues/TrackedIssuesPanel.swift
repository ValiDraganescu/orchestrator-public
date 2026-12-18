import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Issues tool window: the issues this agent tracks
/// (`TerminalSession.trackedIssues`, filled by the agent through the
/// `tracked_issue_*` tools; `Sources/OrchestratorCore/TrackedIssues/CLAUDE.md`),
/// grouped New / Discussed / In progress / Done. The ribbon's icon collapses it. The operator can change a status, remove
/// an issue or add one; the agent reads the list again with `tracked_issues`.
struct TrackedIssuesPanel: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var store: TerminalStore

    @AppStorage("toolWindow.issues.hideDone") private var hideDone = false
    @State private var draft = ""
    /// The issues whose detail shows in full.
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            if session.trackedIssues.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            input
        }
        // On the terminal's sheet, beside the terminal: no ground of its own.
    }

    // MARK: Header

    private var header: some View {
        ToolWindowHeader(window: .issues, subtitle: summary) {
            Menu {
                Toggle("Hide Done", isOn: $hideDone)
                Divider()
                Button("Remove Done Issues") { store.clearDoneTrackedIssues(in: session) }
                    .disabled(!session.trackedIssues.contains { $0.status == .done })
                Button("Copy All as Markdown") { copy(markdown(session.trackedIssues)) }
                    .disabled(session.trackedIssues.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Options")
            .accessibilityLabel("Issues options")
        }
    }

    private var summary: String {
        let open = session.trackedIssues.filter { $0.status != .done }.count
        let done = session.trackedIssues.count - open
        if session.trackedIssues.isEmpty { return "" }
        return done == 0 ? "\(open) open" : "\(open) open · \(done) done"
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    switch row {
                    case .header(let status, let count):
                        TrackedIssueSectionHeader(status: status, count: count)
                    case .issue(let issue):
                        TrackedIssueRow(
                            issue: issue,
                            isExpanded: expanded.contains(issue.id),
                            onToggleExpanded: { toggle(issue.id) },
                            onStatus: { store.updateTrackedIssue(issue.number, in: session, TrackedIssueChange(status: $0)) },
                            onCopy: { copy(markdown([issue])) },
                            onRemove: { store.removeTrackedIssue(issue.number, from: session) }
                        )
                    }
                }
            }
            .padding(.vertical, AppShellTokens.paddingXS)
        }
        .frame(maxHeight: .infinity)
    }

    /// One flat row array (headers and issues), so the stack stays lazy.
    private var rows: [TrackedIssueListRow] {
        var out: [TrackedIssueListRow] = []
        for status in TrackedIssueStatus.allCases {
            if status == .done, hideDone { continue }
            let issues = session.trackedIssues.filter { $0.status == status }
            guard !issues.isEmpty else { continue }
            out.append(.header(status, issues.count))
            out += issues.map(TrackedIssueListRow.issue)
        }
        return out
    }

    private var empty: some View {
        VStack(spacing: AppShellTokens.paddingS) {
            Spacer()
            Image(systemName: ToolWindow.issues.symbol)
                .scaledFont(.system(size: 22))
                .foregroundStyle(AppShellTokens.tertiaryInk)
            Text("No issues tracked")
                .scaledFont(.system(size: 12, weight: .semibold))
            Text("Ask the agent to track the issues it finds and they show up here, as new, discussed, in progress or done.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
            Spacer()
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Input

    private var input: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: "plus")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextField("Add an issue", text: $draft)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12))
                .onSubmit(add)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .frame(height: 32)
    }

    private func add() {
        if store.addTrackedIssue(to: session, title: draft) != nil { draft = "" }
    }

    private func toggle(_ id: UUID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func markdown(_ issues: [TrackedIssue]) -> String {
        issues.map { issue in
            var lines = ["- [\(issue.status == .done ? "x" : " ")] #\(issue.number) \(issue.title) (\(issue.status.label.lowercased()))"]
            if let location = issue.location { lines.append("  - Where: `\(location)`") }
            if let detail = issue.detail { lines.append("  - \(detail.replacingOccurrences(of: "\n", with: "\n    "))") }
            if let note = issue.note { lines.append("  - Note: \(note.replacingOccurrences(of: "\n", with: "\n    "))") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }
}

enum TrackedIssueListRow: Identifiable {
    case header(TrackedIssueStatus, Int)
    case issue(TrackedIssue)

    var id: String {
        switch self {
        case .header(let s, _): return "h-\(s.rawValue)"
        case .issue(let i): return i.id.uuidString
        }
    }
}
