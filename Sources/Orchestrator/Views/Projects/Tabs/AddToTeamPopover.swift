import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The tab bar's "+" popover. It opens on New agent (`NewAgentPane`: engine,
/// model, effort, recent configurations; no agent list in the way). Agents |
/// Terminals | Runs are filterable lists of what the project already has
/// (click to open it); Terminals and Runs keep their New buttons under the
/// list. New things start in the picked checkout.
struct AddToTeamPopover: View {
    @ObservedObject var root: RootProject
    let close: () -> Void
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var configStore: RunConfigStore
    @State private var kind: Kind = .newAgent
    @State private var filter = ""

    enum Kind: String, CaseIterable, Identifiable {
        case newAgent = "New agent"
        case agents = "Agents"
        case terminals = "Terminals"
        case runs = "Runs"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Picker("", selection: $kind) {
                ForEach(Kind.allCases) { k in
                    Text(count(k).map { "\(k.rawValue)  \($0)" } ?? k.rawValue).tag(k)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if kind == .newAgent {
                NewAgentPane(root: root, run: run)
            } else {
                SearchBar(placeholder: "Filter \(kind.rawValue.lowercased())\u{2026}", text: $filter)
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        switch kind {
                        case .newAgent: EmptyView()
                        case .agents: agentRows
                        case .terminals: shellRows
                        case .runs: runRows
                        }
                    }
                }
                .frame(height: 210)
                if kind != .agents {
                    Divider()
                    Text("NEW")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                    createButtons
                }
            }
        }
        .padding(AppShellTokens.paddingM)
        .frame(width: 400)
        .onChange(of: kind) { _, _ in filter = "" }
    }

    private var actions: ProjectSpawnActions {
        ProjectSpawnActions(root: root, store: store, state: state)
    }

    private func matches(_ text: String) -> Bool {
        filter.isEmpty || text.localizedCaseInsensitiveContains(filter)
    }

    private func count(_ k: Kind) -> Int? {
        switch k {
        case .newAgent: return nil
        case .agents: return root.workspaceAgents.count
        case .terminals: return SessionTabs.shells(in: root.children).count
        case .runs: return configStore.snapshot(forProjectPath: root.cwd).count
        }
    }

    // MARK: Lists

    @ViewBuilder
    private var agentRows: some View {
        let agents = root.workspaceAgents.filter { matches($0.displayTitle) }
        if agents.isEmpty { emptyRow("No agents") }
        ForEach(agents) { agent in
            SessionListRow(session: agent, isAgent: true) { open(agent) }
        }
    }

    @ViewBuilder
    private var shellRows: some View {
        let shells = SessionTabs.shells(in: root.children).filter { matches($0.displayTitle) }
        if shells.isEmpty { emptyRow("No terminals") }
        ForEach(shells) { shell in
            SessionListRow(session: shell, isAgent: false) { open(shell) }
        }
    }

    @ViewBuilder
    private var runRows: some View {
        let entries = configStore.snapshot(forProjectPath: root.cwd).filter { matches($0.config.name) }
        if entries.isEmpty { emptyRow("No run configurations") }
        ForEach(entries, id: \.ref.id) { entry in
            RunListRow(
                entry: entry,
                actions: RunConfigActions(config: entry.config, projectPath: root.cwd, checkout: state.runCheckout,
                                          store: store, configStore: configStore, state: state)
            ) {
                state.selectRunConfig(entry.config.name)
                close()
            }
        }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(filter.isEmpty ? text : "No match")
            .scaledFont(.system(size: 11))
            .foregroundStyle(AppShellTokens.tertiaryInk)
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, AppShellTokens.paddingS)
    }

    private func open(_ session: TerminalSession) {
        state.selectTerminalSession(session.id)
        close()
    }

    // MARK: New

    @ViewBuilder
    private var createButtons: some View {
        switch kind {
        case .newAgent, .agents:
            EmptyView()
        case .terminals:
            FlowRow {
                CreateButton(title: "Shell here", icon: .terminal) { run { actions.spawnShell() } }
                CreateButton(title: "\(OpenInEditors.nativeTerminal()?.name ?? "Terminal") window", icon: .terminal) {
                    run { actions.openNativeTerminal() }
                }
            }
        case .runs:
            FlowRow {
                CreateButton(title: "New run\u{2026}", icon: .run) {
                    run { state.runConfigEditTarget = .new(projectPath: root.cwd) }
                }
            }
        }
    }

    /// Closes the popover first: a sheet raised while it is up is dropped.
    func run(_ action: @escaping () -> Void) {
        close()
        DispatchQueue.main.async(execute: action)
    }
}

struct CreateButton: View {
    enum Icon {
        case engine(AgentEngine)
        case agent
        case terminal
        case run
    }

    let title: String
    let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                iconView
                Text(title).scaledFont(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .engine(let engine):
            AgentEngineLogo(engine.mark, size: 11)
        case .agent:
            Image(systemName: "sparkle")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
        case .terminal:
            Image(systemName: "terminal")
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
        case .run:
            Image(systemName: "play.fill")
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(.green)
        }
    }
}

/// Wraps its children onto as many lines as they need.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
