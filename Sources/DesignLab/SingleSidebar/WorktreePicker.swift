import SwiftUI
import OrchestratorUI

/// Second row of the scope card: which checkout of the current project
/// the Team section shows.
struct WorktreePickerRow: View {
    let project: MockProjectEntry
    @Binding var scope: WorktreeScope
    let onNewWorktree: () -> Void

    private var current: MockWorktree? {
        if case .worktree(let id) = scope { return project.worktree(id) }
        return nil
    }

    var body: some View {
        PickerBarRow(
            title: current?.name ?? "All worktrees",
            subtitle: current?.branch ?? "\(project.worktrees.count) checkouts",
            help: "Show Team agents for one checkout",
            leading: { WorktreeSwatch(worktree: current, size: 22) },
            trailing: {
                WaitingPill(count: project.hiddenWaiting(outside: scope))
                    .help("Agents in other checkouts are waiting for you")
            },
            popover: { close in
                WorktreePickerList(project: project, scope: $scope, onNewWorktree: {
                    close()
                    onNewWorktree()
                }, onPicked: close)
            }
        )
    }
}

struct WorktreePickerList: View {
    let project: MockProjectEntry
    @Binding var scope: WorktreeScope
    let onNewWorktree: () -> Void
    let onPicked: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            pickRow(.all, worktree: nil, title: "All worktrees", detail: "Every agent, grouped",
                    agents: project.agents.count, waiting: project.waiting)
            PickerSectionHeader("Main")
            ForEach(project.worktrees.filter(\.isMain)) { row(for: $0) }
            let linked = project.worktrees.filter { !$0.isMain }
            if !linked.isEmpty {
                PickerSectionHeader("Worktrees")
                ForEach(linked) { row(for: $0) }
            }
            Divider().padding(.vertical, 4)
            PickerActionRow("New Worktree\u{2026}", action: onNewWorktree)
        }
        .padding(6)
        .frame(width: 320)
    }

    private func row(for wt: MockWorktree) -> some View {
        pickRow(.worktree(wt.id), worktree: wt, title: wt.name, detail: wt.branch,
                agents: project.agents(in: wt.id).count, waiting: project.waiting(in: wt.id))
    }

    private func pickRow(_ value: WorktreeScope, worktree: MockWorktree?, title: String,
                         detail: String, agents: Int, waiting: Int) -> some View {
        Button {
            scope = value
            onPicked()
        } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                WorktreeSwatch(worktree: worktree, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                WaitingPill(count: waiting)
                Text(agents == 0 ? "no agents" : "\(agents) \(agents == 1 ? "agent" : "agents")")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(scope == value ? 1 : 0)
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(PickerRowStyle())
    }
}
