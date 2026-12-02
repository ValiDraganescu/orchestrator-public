import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// Under the editor: one tab per statement that returned rows (Result 1…N),
/// Messages (command tags, notices, errors, the text sent), History (this
/// connection's console history); Grid | JSON; the status bar.
struct ResultsPane: View {
    @ObservedObject var run: ConsoleRunModel
    let connection: DatabaseConnection?
    /// Prefix of the grid's identity (the console tab, the saved query).
    let key: String
    /// History row → back into the editor.
    var onUseSQL: ((String) -> Void)?
    @EnvironmentObject private var store: DatabaseExplorerStore

    var body: some View {
        VStack(spacing: 0) {
            tabsBar
            Divider().opacity(0.4)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusBar
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
    }

    private var resultIndices: [Int] {
        guard let statements = run.outcome?.run.statements else { return [] }
        return statements.indices.filter { !statements[$0].columns.isEmpty }
    }

    private var currentResult: (index: Int, result: StatementResult)? {
        guard case .result(let i) = run.tab, let statements = run.outcome?.run.statements, i < statements.count else { return nil }
        return (i, statements[i])
    }

    private var tabsBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(resultIndices.enumerated()), id: \.element) { n, i in
                tabButton("Result \(n + 1)", .result(i))
            }
            tabButton("Messages", .messages, badge: run.messages.contains { $0.level == .error })
            tabButton("History", .history)
            Spacer()
            if currentResult != nil {
                Picker("View", selection: $run.showJSON) {
                    Text("Grid").tag(false)
                    Text("JSON").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
                .controlSize(.small)
                copyMenu
            }
            if run.tab == .messages, !run.messages.isEmpty {
                Button("Clear") { run.clearMessages() }.buttonStyle(.borderless).controlSize(.small)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 4)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func tabButton(_ title: String, _ tab: ResultsTab, badge: Bool = false) -> some View {
        Button {
            run.tab = tab
            if tab == .history, let id = connection?.id { run.showHistory(for: id, store: store, projectID: connection?.projectID ?? UUID()) }
        } label: {
            HStack(spacing: 4) {
                Text(title).scaledFont(.system(size: 11.5, weight: run.tab == tab ? .semibold : .regular))
                if badge { Circle().fill(DatabasesStyle.prod).frame(width: 6, height: 6) }
            }
            .foregroundStyle(run.tab == tab ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall).fill(run.tab == tab ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var copyMenu: some View {
        Menu {
            ForEach(ResultFormat.allCases, id: \.self) { format in
                Button("Copy all as \(format.title)") {
                    guard let r = currentResult?.result else { return }
                    DatabasesStyle.copy(format.render(columns: r.columns, rows: r.rows))
                }
            }
        } label: {
            Text("Copy ▾").scaledFont(.system(size: 11.5))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private var content: some View {
        switch run.tab {
        case .result:
            if let (i, result) = currentResult {
                if run.showJSON {
                    JSONResultView(result: result, identity: "\(key):\(run.runNumber):\(i)")
                } else {
                    ResultGrid(result: result, identity: "\(key):\(run.runNumber):\(i)")
                }
            } else {
                placeholder
            }
        case .messages:
            messages
        case .history:
            history
        }
    }

    private var placeholder: some View {
        Text(run.isRunning ? "Running…" : "Run a query: its rows show here.")
            .scaledFont(.callout)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if run.messages.isEmpty {
                        Text("No messages yet.").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk).padding(AppShellTokens.paddingL)
                    }
                    ForEach(run.messages) { m in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(m.date, format: .dateTime.hour().minute().second())
                                .scaledFont(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(AppShellTokens.tertiaryInk)
                            Text(m.text)
                                .scaledFont(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(color(m.level))
                                .textSelection(.enabled)
                                .lineLimit(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(m.id)
                    }
                }
                .padding(AppShellTokens.paddingM)
            }
            .onChange(of: run.messages.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func color(_ level: ConsoleMessage.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .notice: return DatabasesStyle.staging
        case .success: return Color.primary
        case .error: return DatabasesStyle.prod
        }
    }

    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if run.history.isEmpty {
                    Text(connection == nil ? "Pick a connection." : "Nothing ran on this connection yet.")
                        .scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk).padding(AppShellTokens.paddingL)
                }
                ForEach(run.history) { h in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(DatabasesStyle.relative(h.ranAt)).scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk).frame(width: 80, alignment: .leading)
                        Text(h.sql.replacingOccurrences(of: "\n", with: " "))
                            .scaledFont(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(h.outcome).scaledFont(.caption).foregroundStyle(h.outcome.hasPrefix("failed") || h.outcome.hasPrefix("error") ? DatabasesStyle.prod : .secondary)
                            .lineLimit(1)
                        if let ms = h.durationMs {
                            Text("\(Int(ms.rounded())) ms").scaledFont(.caption.monospacedDigit()).foregroundStyle(AppShellTokens.tertiaryInk)
                        }
                    }
                    .padding(.horizontal, AppShellTokens.paddingL)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { onUseSQL?(h.sql) }
                    .contextMenu {
                        if onUseSQL != nil { Button("Put in the Editor") { onUseSQL?(h.sql) } }
                        Button("Copy SQL") { DatabasesStyle.copy(h.sql) }
                    }
                    Divider().opacity(0.25)
                }
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            if run.isRunning {
                ProgressView().controlSize(.mini)
                Text(run.awaitingApproval ? "Waiting for your approval…" : "Running…").scaledFont(.caption)
            } else if let (_, r) = currentResult {
                Label("\(r.rows.count) rows", systemImage: "circle.fill")
                    .labelStyle(StatusDotLabel())
                if r.truncated {
                    Text("truncated at the row limit (\(run.rowLimit))").foregroundStyle(DatabasesStyle.staging)
                }
            } else if let tag = run.outcome?.run.statements.last?.commandTag, !tag.isEmpty {
                Text(tag)
            }
            if let d = run.outcome?.run.duration, !run.isRunning {
                Text(DatabasesStyle.duration(d))
            }
            Spacer()
            if let connection {
                Text(connection.writes == .readOnly ? "read-only" : "writes ask first")
                Text("\(connection.database) @ \(connection.host) · \(connection.user)")
            }
        }
        .scaledFont(.system(size: 11))
        .foregroundStyle(AppShellTokens.secondaryInk)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 4)
        .background(AppShellTokens.sidebarBackground, in: Rectangle())
    }
}

private struct StatusDotLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            Circle().fill(DatabasesStyle.local).frame(width: 6, height: 6)
            configuration.title
        }
    }
}

/// The result as a JSON array, rendered off the main actor.
struct JSONResultView: View {
    let result: StatementResult
    let identity: String
    @State private var text: String?

    var body: some View {
        Group {
            if let text {
                ReadOnlyCodeView(text: text, language: .json, wraps: false)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: identity) {
            text = nil
            let r = result
            text = await Task.detached { ResultFormat.json.render(columns: r.columns, rows: r.rows) }.value
        }
    }
}
