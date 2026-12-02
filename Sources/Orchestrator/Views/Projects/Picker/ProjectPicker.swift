import SwiftUI
import UniformTypeIdentifiers
import OrchestratorUI
import OrchestratorCore

/// The current project, first in the window toolbar over the content
/// column, before the starred chips. Click for the full list (popover);
/// right-click for the project actions. Its orange count surfaces agents
/// waiting for you in the projects you're NOT looking at.
struct ProjectPickerButton: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    @State private var isRenaming = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool
    @State private var open = false
    /// Bumped on every agent activity change so the waiting counts (read
    /// from sessions this view doesn't observe) re-render.
    @State private var activityTick = 0

    private var others: [RootProject] { store.roots.filter { $0.id != root.id } }

    var body: some View {
        Group {
            if isRenaming {
                renameField
            } else {
                Button { open.toggle() } label: { label }
                    .buttonStyle(.plain)
                    .help("Switch project\n\(root.displayCwd)")
                    .solidPopover(isPresented: $open, arrowEdge: .bottom) {
                        ProjectPickerList(currentID: root.id) { open = false }
                    }
                    .contextMenu { contextMenu }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: RootRename.begin)) { note in
            guard (note.object as? RootProject.ID) == root.id else { return }
            draft = root.customTitle ?? root.autoTitle
            isRenaming = true
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            ProjectIconBadge(root: root, size: 22)
            Text(root.displayTitle)
                .scaledFont(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            let _ = activityTick
            WaitingPill(count: others.reduce(0) { $0 + ProjectAttention.waiting(in: $1) })
                .help("Agents in other projects are waiting for you")
            Image(systemName: "chevron.down")
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        // The toolbar item's own Liquid Glass capsule is the background;
        // the icon keeps clear of its rounded left end.
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .contentShape(Capsule())
    }

    private var renameField: some View {
        HStack(spacing: 6) {
            ProjectIconBadge(root: root, size: 22)
            TextField("Project name", text: $draft)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12, weight: .semibold))
                .focused($fieldFocused)
                .onSubmit { commitRename() }
                .onExitCommand { isRenaming = false }
                .onAppear { fieldFocused = true }
                .onChange(of: fieldFocused) { _, focused in
                    if !focused { commitRename() }
                }
        }
        .frame(width: 220)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    private func commitRename() {
        guard isRenaming else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        root.setCustomTitle(trimmed.isEmpty ? nil : trimmed)
        store.notifyChanged()
        store.scheduleSave()
        isRenaming = false
    }

    private var contextMenu: some View {
        ProjectActionsMenuItems(root: root, state: state, store: store)
    }
}

/// Attention counts per project, for the picker's pills.
@MainActor
enum ProjectAttention {
    static func waiting(in root: RootProject) -> Int {
        root.claudeAgents.filter { $0.isRunning && $0.activity.needsInput }.count
    }
}

/// The project picker's popover: type to filter, ↑/↓ to move, Return to
/// open. In Manual sort, rows drag to reorder.
struct ProjectPickerList: View {
    let currentID: RootProject.ID
    let close: () -> Void
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searchFocused: Bool

    private var filtered: [RootProject] {
        let all = store.orderedRoots
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(query) || $0.cwd.localizedCaseInsensitiveContains(query)
        }
    }

    private var canReorder: Bool { store.projectSortMode == .manual && query.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchBar
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, root in
                            row(root, highlighted: index == highlighted)
                                .id(root.id)
                        }
                        if filtered.isEmpty {
                            Text("No project matches \u{201C}\(query)\u{201D}")
                                .scaledFont(.system(size: 11))
                                .foregroundStyle(AppShellTokens.secondaryInk)
                                .padding(12)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { _, i in
                    if filtered.indices.contains(i) { proxy.scrollTo(filtered[i].id) }
                }
            }
            .frame(height: min(460, CGFloat(max(filtered.count, 1)) * 44 + 12))
            Divider()
            VStack(spacing: 0) {
                PickerActionRow("Open Project\u{2026}", icon: "folder") {
                    close()
                    ProjectOpener.pickAndAddRoot(state: state, store: store)
                }
                PickerActionRow("Create Project\u{2026}", icon: "folder.badge.plus") {
                    close()
                    ProjectOpener.createAndAddRoot(state: state, store: store)
                }
            }
            .padding(6)
        }
        .frame(width: 380)
        .onAppear {
            searchFocused = true
            highlighted = filtered.firstIndex { $0.id == currentID } ?? 0
        }
        .onChange(of: query) { _, _ in highlighted = 0 }
    }

    private var searchBar: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: "magnifyingglass")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextField("Switch project\u{2026}", text: $query)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 13))
                .focused($searchFocused)
                .onSubmit(pickHighlighted)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
            sortMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ProjectSortMode.allCases, id: \.self) { mode in
                Button {
                    store.projectSortMode = mode
                } label: {
                    if store.projectSortMode == mode {
                        Label(label(for: mode), systemImage: "checkmark")
                    } else {
                        Text(label(for: mode))
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort projects")
    }

    private func label(for mode: ProjectSortMode) -> String {
        switch mode {
        case .usage: return "By Usage"
        case .dateAdded: return "By Date Added"
        case .manual: return "Manual (drag to reorder)"
        }
    }

    private func move(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        highlighted = min(max(highlighted + delta, 0), filtered.count - 1)
    }

    private func pickHighlighted() {
        guard filtered.indices.contains(highlighted) else { return }
        pick(filtered[highlighted])
    }

    private func pick(_ root: RootProject) {
        state.selectRoot(root.id, store: store)
        close()
    }

    @ViewBuilder
    private func row(_ root: RootProject, highlighted: Bool) -> some View {
        let base = Button { pick(root) } label: {
            ProjectPickerRowLabel(root: root, isCurrent: root.id == currentID)
        }
        .buttonStyle(PickerRowStyle(highlighted: highlighted))
        // Over the row's reserved trailing slot: toggles without picking.
        .overlay(alignment: .trailing) {
            StarToggle(isStarred: store.isStarred(root.id)) { store.setStarred(root.id, $0) }
                .padding(.trailing, AppShellTokens.paddingM)
        }
        .contextMenu {
            ProjectActionsMenuItems(root: root, state: state, store: store)
        }
        if canReorder {
            base
                .draggable(root.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first, let dragged = UUID(uuidString: raw) else { return false }
                    reorder(dragged, before: root.id)
                    return true
                }
        } else {
            base
        }
    }

    /// Manual sort: drop `dragged` just before `target`.
    private func reorder(_ dragged: UUID, before target: UUID) {
        guard dragged != target else { return }
        var ids = store.orderedRoots.map(\.id)
        guard let from = ids.firstIndex(of: dragged) else { return }
        ids.remove(at: from)
        ids.insert(dragged, at: ids.firstIndex(of: target) ?? ids.count)
        store.setProjectManualOrder(ids)
    }
}

/// One project in the picker popover.
private struct ProjectPickerRowLabel: View {
    @ObservedObject var root: RootProject
    let isCurrent: Bool
    /// Bumped on every agent activity change: the badge reads sessions
    /// this view doesn't observe.
    @State private var activityTick = 0

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            ProjectIconBadge(root: root, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(root.displayTitle)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(root.displayCwd)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            SecurityProjectBadge(projectID: root.id)
            EnvSetBadge(root: root)
            ClaudeProfileBadge(root: root)
            let _ = activityTick
            ProjectActivityBadge(root: root)
            Image(systemName: "checkmark")
                .scaledFont(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .opacity(isCurrent ? 1 : 0)
            // Room for the list's `StarToggle` overlay.
            Color.clear.frame(width: 14, height: 1)
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
    }
}

/// Star button on a project row: filled yellow when starred (shown in the
/// toolbar strip), a faint outline otherwise.
private struct StarToggle: View {
    let isStarred: Bool
    let set: (Bool) -> Void

    var body: some View {
        Button { set(!isStarred) } label: {
            Image(systemName: isStarred ? "star.fill" : "star")
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(isStarred ? Color.yellow : Color.secondary.opacity(0.45))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isStarred ? "Unstar (remove from the toolbar)" : "Star (one-click switch in the toolbar)")
    }
}
