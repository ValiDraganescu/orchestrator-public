import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorSecurity
import OrchestratorCodeIntel

/// The project's checkouts, as one picker at the top of the sidebar. Shows the picked checkout; the popover lists every checkout
/// (main first, then the linked worktrees in tab order, reordered by drag;
/// a worktree whose agents another agent spawned nests under that agent's
/// checkout, collapsed until opened) with what its agents are doing, its right-click actions (`WorktreeMenuItems`) and
/// New Worktree. Picking one sets the project's `worktreeScope`.
struct WorktreePicker: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @State private var open = false
    /// Bumped on every agent activity change: the rows read sessions this
    /// view doesn't observe.
    @State private var activityTick = 0
    @State private var hovering = false
    /// Checkouts whose nested worktrees the popover shows. Starts empty
    /// (all collapsed); kept while the project's sidebar lives (it's
    /// rebuilt per project, so each project has its own).
    @State private var expanded: Set<WorktreeScope> = []

    var body: some View {
        let _ = activityTick
        let choices = WorktreeChoices.choices(for: root)
        let current = WorktreeChoices.resolved(state.worktreeScope, in: choices)
        let choice = choices.first { $0.scope == current } ?? choices[0]
        VStack(alignment: .leading, spacing: 4) {
            Text("WORKTREE")
                .scaledFont(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .padding(.leading, 4)
            Button { open.toggle() } label: {
                HStack(spacing: AppShellTokens.paddingS) {
                    WorktreeChoiceLabel(root: root, choice: choice, emphasized: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                // A platter on the glass sidebar (not glass: no glass on
                // glass), outlined in the worktree's color.
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .fill(Color.primary.opacity(hovering || open ? 0.10 : 0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .strokeBorder(choice.color?.opacity(0.6) ?? Color.primary.opacity(0.08), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(Self.path(of: choice, root: root))
            .contextMenu { WorktreeMenuItems(root: root, choice: choice) }
            .solidPopover(isPresented: $open, arrowEdge: .bottom) {
                WorktreePickerList(root: root, choices: choices, current: current, expanded: $expanded) { open = false }
            }
        }
        .worktreeUpkeep(root: root, choices: choices)
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
    }

    static func path(of choice: WorktreeChoice, root: RootProject) -> String {
        if case .worktree(let path) = choice.scope { return path }
        return root.cwd
    }
}

/// The picker's popover: one row per checkout, then New Worktree. The main
/// checkout is pinned first; the worktrees under it reorder by drag, live,
/// into `RootProject.worktreeOrder` (persisted).
private struct WorktreePickerList: View {
    @ObservedObject var root: RootProject
    let choices: [WorktreeChoice]
    let current: WorktreeScope
    @Binding var expanded: Set<WorktreeScope>
    let close: () -> Void
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    /// The worktree being dragged. Cleared once the mouse button is up: a
    /// drag dropped outside any row never reaches `performDrop`.
    @State private var dragging: String?
    /// The rows' natural height: the scroll view takes it, up to
    /// `maxRowsHeight`, so a short list doesn't scroll and a tall one does.
    @State private var rowsHeight: CGFloat = 0
    private static let maxRowsHeight: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ScrollView(.vertical) {
                rows
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: rowsHeight > 0 ? min(rowsHeight, Self.maxRowsHeight) : nil)
            Divider().padding(.vertical, 4)
            Button {
                close()
                // Raised once the popover has gone, or AppKit drops it.
                DispatchQueue.main.async { state.worktreeSpawnTarget = root }
            } label: {
                Label("New Worktree\u{2026}", systemImage: "plus")
                    .scaledFont(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppShellTokens.paddingM)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .frame(width: 340)
        .task(id: dragging) {
            guard dragging != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                if NSEvent.pressedMouseButtons & 1 == 0 { dragging = nil; return }
            }
        }
    }

    /// Every checkout row with its agent lines under it. A worktree's row
    /// and lines drag and drop as one.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(WorktreeChoices.outline(choices, expanded: expanded, current: current)) { line in
                if line.choice.scope == .main {
                    group(line)
                } else {
                    let path = WorktreePicker.path(of: line.choice, root: root)
                    group(line)
                        .opacity(dragging == path ? 0.4 : 1)
                        .onDrag {
                            dragging = path
                            return NSItemProvider(object: path as NSString)
                        }
                        .onDrop(of: [.plainText], delegate: RowDrop(target: path, list: self))
                }
            }
        }
    }

    private func group(_ line: WorktreeChoices.OutlineRow) -> some View {
        let choice = line.choice
        let indent = CGFloat(line.depth) * 16
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Spacer().frame(width: indent)
                DisclosureToggle(line: line) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if line.isExpanded { expanded.remove(choice.scope) } else { expanded.insert(choice.scope) }
                    }
                }
                WorktreePickerRow(root: root, choice: choice, isCurrent: choice.scope == current,
                                  hiddenNested: line.isExpanded ? 0 : line.descendants) {
                    state.worktreeScope = choice.scope
                    close()
                } close: { close() }
            }
            WorktreeAgentLines(agents: choice.agents, selectedID: state.selectedSessionID) { agent in
                // The checkout first (its own record), then the agent:
                // `selectTerminalSession` stores it as that checkout's
                // last agent.
                state.selectWorktreeScope(choice.scope)
                state.selectTerminalSession(agent.id)
                close()
            }
            .padding(.leading, indent + DisclosureToggle.width)
        }
    }

    /// The chevron before a checkout with nested worktrees (and how many
    /// while it's collapsed); room for one elsewhere, so names line up.
    private struct DisclosureToggle: View {
        let line: WorktreeChoices.OutlineRow
        let toggle: () -> Void
        static let width: CGFloat = 14

        var body: some View {
            if line.descendants > 0 {
                Button(action: toggle) {
                    Image(systemName: line.isExpanded ? "chevron.down" : "chevron.right")
                        .scaledFont(.system(size: 8, weight: .bold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .frame(width: Self.width, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(line.isExpanded
                    ? "Hide the \(line.descendants) worktree\(line.descendants == 1 ? "" : "s") its agents spawned"
                    : "Show the \(line.descendants) worktree\(line.descendants == 1 ? "" : "s") its agents spawned")
            } else {
                Spacer().frame(width: Self.width)
            }
        }
    }

    private var linkedPaths: [String] {
        choices.filter { $0.scope != .main }.map { WorktreePicker.path(of: $0, root: root) }
    }

    /// Live reorder: the dragged worktree takes the hovered one's slot.
    fileprivate func hover(over target: String) {
        var order = linkedPaths
        guard let dragged = dragging, dragged != target,
              let from = order.firstIndex(of: dragged), let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(dragged, at: to)
        withAnimation(.easeOut(duration: 0.15)) { root.worktreeOrder = order }
        store.scheduleSave()
    }

    fileprivate var isDragging: Bool { dragging != nil }
    fileprivate func endDrag() { dragging = nil }

    private struct RowDrop: DropDelegate {
        let target: String
        let list: WorktreePickerList

        func validateDrop(info: DropInfo) -> Bool { list.isDragging }
        func dropEntered(info: DropInfo) { list.hover(over: target) }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            list.endDrag()
            return true
        }
    }
}

private struct WorktreePickerRow: View {
    @ObservedObject var root: RootProject
    let choice: WorktreeChoice
    let isCurrent: Bool
    /// Nested worktrees folded under this row, counted beside its name.
    var hiddenNested = 0
    let onPick: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: AppShellTokens.paddingS) {
                // Each agent has its own line under the row: no summary strip.
                WorktreeChoiceLabel(root: root, choice: choice, emphasized: isCurrent, showsActivity: false)
                if hiddenNested > 0 {
                    Text("+\(hiddenNested)")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .help("\(hiddenNested) worktree\(hiddenNested == 1 ? "" : "s") its agents spawned, folded")
                }
                if isCurrent {
                    Image(systemName: "checkmark")
                        .scaledFont(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(Color.primary.opacity(isCurrent ? 0.10 : hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(WorktreePicker.path(of: choice, root: root))
        .contextMenu { WorktreeMenuItems(root: root, choice: choice, close: close) }
    }
}

/// Icon, name, branch, agent activity and the CVE Watch branch-delta shield
/// of one checkout.
private struct WorktreeChoiceLabel: View {
    @ObservedObject var root: RootProject
    let choice: WorktreeChoice
    let emphasized: Bool
    /// The agents' summary strip; off in the popover, where each agent
    /// has its own line (`WorktreeAgentLines`).
    var showsActivity = true
    @EnvironmentObject private var security: SecurityStore

    /// Vulnerabilities this checkout's dependency changes bring in.
    private var introduced: Int {
        security.checkoutDeltas[WorktreePicker.path(of: choice, root: root)]?.introduced.count ?? 0
    }

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ScopeSwatch(color: choice.color, symbol: choice.symbol, image: choice.image, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.name)
                    .scaledFont(.system(size: 12, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let branch = choice.branch, branch != choice.name {
                    Text(branch)
                        .scaledFont(.system(size: 10, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: AppShellTokens.paddingS)
            if showsActivity { AgentStatusStrip(summary: AgentActivitySummary(choice.agents)) }
            CodeIntelBadge(workspace: CodeWorkspaces.shared.workspace(for: WorktreePicker.path(of: choice, root: root)))
            if introduced > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "exclamationmark.shield.fill")
                    Text("\(introduced)").monospacedDigit()
                }
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(.red)
                .help("Brings in \(introduced) known vulnerabilit\(introduced == 1 ? "y" : "ies") the main branch doesn't have (the Security tool window)")
            }
        }
    }
}

extension View {
    /// Keeps the project's checkout list current while the picker shows.
    func worktreeUpkeep(root: RootProject, choices: [WorktreeChoice]) -> some View {
        modifier(WorktreeUpkeep(root: root, choices: choices))
    }
}

/// Re-probes `git worktree list` every 10s (worktrees come and go from
/// terminals too), cleans up after worktrees removed outside Orchestrator
/// (`WorktreeActions.dropVanishedWorktrees`), and asks for every
/// worktree's generated icon.
private struct WorktreeUpkeep: ViewModifier {
    @ObservedObject var root: RootProject
    let choices: [WorktreeChoice]
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var icons = WorktreeIconService.shared

    func body(content: Content) -> some View {
        content
            .onAppear { root.refreshLinkedWorktrees() }
            .task(id: root.id) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    root.refreshLinkedWorktrees()
                }
            }
            .onReceive(root.$linkedWorktrees) { _ in
                // Deferred: the publisher replays on subscribe, mid-update.
                Task { @MainActor in WorktreeActions.dropVanishedWorktrees(of: root, store: store, state: state) }
            }
            .task(id: choices.map(\.id)) {
                for choice in choices {
                    guard case .worktree(let path) = choice.scope else { continue }
                    icons.request(path: path, name: choice.name, branch: choice.branch)
                }
            }
    }
}
