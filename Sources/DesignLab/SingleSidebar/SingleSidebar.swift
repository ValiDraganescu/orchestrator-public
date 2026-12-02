import SwiftUI
import OrchestratorUI

/// The one sidebar: a scope card (project picker over worktree picker),
/// the Workspace/Files switch, then the project's sections. Only Team
/// reacts to the worktree scope; everything else is as today.
struct SingleSidebar: View {
    @ObservedObject var model: SingleSidebarModel

    @State private var filter = ""
    @State private var terminalsExpanded = true
    @State private var runsExpanded = true
    @State private var teamExpanded = true

    private var project: MockProjectEntry { model.project }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    scopeCard
                        .padding(.horizontal, 8)
                        .padding(.bottom, AppShellTokens.paddingM)
                    modeSwitcher
                        .padding(.horizontal, 10)
                        .padding(.bottom, AppShellTokens.paddingM)
                    SearchBar(placeholder: "Filter\u{2026}", text: $filter)
                        .padding(.horizontal, 10)
                        .padding(.bottom, AppShellTokens.paddingS)
                    VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                        terminalsSection
                        runsSection
                        teamSection
                    }
                    libraryZone
                }
                .padding(.vertical, AppShellTokens.paddingS)
            }
            Divider()
            StatusFooter(dotColor: AppShellTokens.successDot, label: "MCP online", detail: "0ms") {
                IconButton(symbol: "doc.text.magnifyingglass", help: "Open MCP logs") {}
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.scope.wrappedValue)
    }

    // MARK: Scope card

    private var scopeCard: some View {
        let shape = RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
        return VStack(spacing: 0) {
            ProjectPickerRow(
                projects: SingleSidebarMock.projects,
                current: project,
                onPick: { model.projectID = $0 },
                onAction: act
            )
            Rectangle()
                .fill(Color.secondary.opacity(0.18))
                .frame(height: 0.5)
                .padding(.leading, 38)
            WorktreePickerRow(project: project, scope: model.scope, onNewWorktree: { act("New Worktree…") })
                .overlay(alignment: .leading) {
                    if let tint = currentWorktree?.color {
                        Capsule().fill(tint).frame(width: 3).padding(.vertical, 7)
                    }
                }
        }
        .background(shape.fill(Color.primary.opacity(0.04)))
        .clipShape(shape)
        .overlay(shape.stroke(Color.secondary.opacity(0.15), lineWidth: 0.5))
    }

    private var currentWorktree: MockWorktree? {
        if case .worktree(let id) = model.scope.wrappedValue { return project.worktree(id) }
        return nil
    }

    private var modeSwitcher: some View {
        HStack(spacing: 2) {
            segment("Workspace", icon: "sidebar.left", on: true)
            segment("Files", icon: "folder", on: false)
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func segment(_ label: String, icon: String, on: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(label).font(.system(size: 11, weight: on ? .semibold : .medium))
        }
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(on ? Color.primary.opacity(0.10) : Color.clear)
        )
    }

    // MARK: Sections (unchanged by the pickers)

    private var terminalsSection: some View {
        SidebarSection(title: "Terminals", icon: "terminal", isExpanded: $terminalsExpanded,
                       trailing: { addButton("New terminal") }) {
            ForEach(project.terminals, id: \.self) { name in
                SidebarRow(id: name, isSelected: model.selection == name, label: name,
                           icon: .symbol("terminal"), statusDot: Color.secondary.opacity(0.4),
                           onTap: { model.selection = name }, trailing: { EmptyView() }, contextMenu: { EmptyView() })
            }
        }
    }

    private var runsSection: some View {
        SidebarSection(title: "Runs", icon: "play.rectangle", isExpanded: $runsExpanded,
                       trailing: { addButton("New run configuration") }) {
            Text("No run configurations")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
        }
    }

    private var libraryZone: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            HStack(spacing: AppShellTokens.paddingM) {
                Text("LIBRARY")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)
                Rectangle().fill(Color.secondary.opacity(0.18)).frame(height: 0.5)
            }
            .padding(.horizontal, 10)
            .padding(.top, AppShellTokens.paddingL)
            SidebarRow(id: "sp", isSelected: false, label: "System Prompt", icon: .symbol("text.alignleft"),
                       statusDot: AppShellTokens.successDot, tint: .secondary,
                       onTap: {}, trailing: { EmptyView() }, contextMenu: { EmptyView() })
            SidebarRow(id: "vs", isSelected: false, label: "Video Studio", icon: .symbol("film"),
                       tint: .secondary,
                       onTap: {}, trailing: { EmptyView() }, contextMenu: { EmptyView() })
        }
    }

    private func addButton(_ help: String) -> some View {
        Button { act(help) } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func act(_ text: String) { model.lastAction = text }

    // MARK: Team (scoped)

    private var teamSection: some View {
        let shown = visibleAgents
        let scoped = model.scope.wrappedValue != .all
        let target = currentWorktree.map { $0.isMain ? "main checkout" : $0.name } ?? "main checkout"
        return SidebarSection(title: "Team", icon: "person.2", isExpanded: $teamExpanded,
                              count: scoped ? shown.count : nil,
                              trailing: { addButton("New Claude agent in \(target)") }) {
            if shown.isEmpty, let wt = currentWorktree {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No agents in \(wt.isMain ? "the main checkout" : wt.name)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("Start Claude here") { act("New Claude agent in \(wt.name)") }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
            ForEach(teamEntries(shown), id: \.agent.id) { entry in
                MockTeamRow(
                    agent: entry.agent,
                    isSelected: model.selection == entry.agent.id,
                    depth: entry.depth,
                    tint: entry.tint,
                    branch: entry.agent.forkedFrom != nil ? project.worktree(entry.agent.worktreeID)?.branch : nil,
                    onTap: { model.selection = entry.agent.id }
                )
            }
        }
    }

    private var visibleAgents: [MockAgent] {
        let all = project.agents.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        guard case .worktree(let id) = model.scope.wrappedValue else { return all }
        return all.filter { $0.worktreeID == id }
    }

    private struct Entry {
        let agent: MockAgent
        let depth: Int
        let tint: Color?
    }

    /// Same folding as `WorktreeTeamGrouping.entries`: main-checkout agents
    /// flat and untinted; each worktree as leader + indented members.
    private func teamEntries(_ agents: [MockAgent]) -> [Entry] {
        var out: [Entry] = []
        var emitted = Set<String>()
        for agent in agents {
            guard let wt = project.worktree(agent.worktreeID), !wt.isMain else {
                out.append(Entry(agent: agent, depth: 0, tint: nil))
                continue
            }
            guard emitted.insert(wt.id).inserted else { continue }
            let group = agents.filter { $0.worktreeID == wt.id }
            let leader = group.first { $0.forkedFrom != nil } ?? group[0]
            out.append(Entry(agent: leader, depth: 0, tint: wt.color))
            for member in group where member.id != leader.id {
                out.append(Entry(agent: member, depth: 1, tint: wt.color))
            }
        }
        return out
    }
}
