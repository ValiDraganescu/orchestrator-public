import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The bar over the selection side of the content pane. "+" comes
/// first (`AddToTeamPopover`), then one tab for every agent of the picked
/// checkout and every favorite terminal and run (`FavoriteTabs`), in the order they're dragged into (`RootProject.sessionTabOrder`,
/// persisted). No agent is ever hidden: the tabs scroll sideways when they
/// don't fit, and the selected one is scrolled into view. The project's
/// plain terminals and runs sit in two dropdowns at the end
/// (`SessionDropdowns`). The Treemap toggle is the ribbon's (`ToolWindows/`).
struct SessionTabsBar: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var configStore: RunConfigStore
    @State private var adding = false
    /// Bumped on every agent activity change: which agents belong to the
    /// picked checkout is read from sessions this view doesn't observe.
    @State private var activityTick = 0

    var body: some View {
        let _ = activityTick
        let tabs = SessionTabs.agents(root: root, scope: state.worktreeScope)
        let shells = SessionTabs.favoriteShells(root: root)
        let runs = SessionTabs.favoriteRuns(root: root, entries: configStore.snapshot(forProjectPath: root.cwd))
        // Liquid Glass: "+" is a glass button, the
        // agent tabs and the Terminals / Runs dropdowns glass capsules, all
        // in one container so neighbouring glass blends as one material.
        GlassBarRow(spacing: AppShellTokens.paddingS) {
            addButton
            let ids = root.orderedSessionTabIDs(
                tabs.map(\.session.id.uuidString)
                    + shells.map(\.id.uuidString)
                    + runs.map { RootProject.runTabID($0.config.name) }
            )
            let byID = Dictionary(tabs.map { ($0.session.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            let shellByID = Dictionary(shells.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
            let runByID = Dictionary(runs.map { (RootProject.runTabID($0.config.name), $0) }, uniquingKeysWith: { first, _ in first })
            if !ids.isEmpty {
                ReorderableScrollStrip(
                    ids: ids,
                    spacing: 2,
                    reveal: selectedTabID,
                    onReorder: { order in
                        root.reorderSessionTabs(visible: ids, to: order)
                        store.scheduleSave()
                    }
                ) { id in
                    if let tab = byID[id] {
                        AgentTab(session: tab.session, isSelected: state.selectedSessionID == tab.session.id,
                                 tint: tab.worktreeKey.map { root.worktreeColor(forPath: $0).swiftUIColor },
                                 worktreeKey: tab.worktreeKey, root: root, actions: actions)
                    } else if let shell = shellByID[id] {
                        FavoriteShellTab(session: shell, isSelected: state.selectedSessionID == shell.id, actions: actions)
                    } else if let run = runByID[id] {
                        FavoriteRunTab(entry: run, actions: runActions(for: run),
                                       isSelected: state.selectedRunConfigName == run.config.name)
                    }
                }
                .padding(3)
                .floatingBarCapsule()
                // Room goes to the tabs before the spacer.
                .layoutPriority(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                TerminalsDropdown(root: root, actions: actions)
                RunsDropdown(root: root)
            }
            .padding(3)
            .floatingBarCapsule()
            .fixedSize()
        }
        // The bar floats over the sheet (inset `paddingM` from the pane):
        // its ends line up with the sheet's content, not the sheet's edge.
        .padding(.horizontal, AppShellTokens.paddingM + AppShellTokens.sheetContentInset)
        .padding(.vertical, AppShellTokens.paddingS)
        .onReceive(NotificationCenter.default.publisher(for: AgentActivityChange.notification)) { _ in
            activityTick &+= 1
        }
    }

    private var actions: ProjectSpawnActions {
        ProjectSpawnActions(root: root, store: store, state: state)
    }

    private var selectedTabID: String? {
        state.selectedSessionID?.uuidString ?? state.selectedRunConfigName.map(RootProject.runTabID)
    }

    private func runActions(for entry: RunConfigEntry) -> RunConfigActions {
        RunConfigActions(config: entry.config, projectPath: root.cwd, checkout: state.runCheckout,
                         store: store, configStore: configStore, state: state)
    }

    private var addButton: some View {
        Button { adding.toggle() } label: {
            Image(systemName: "plus")
                .scaledFont(.system(size: 13, weight: .semibold))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help("Add an agent, terminal or run")
        .solidPopover(isPresented: $adding, arrowEdge: .bottom) {
            AddToTeamPopover(root: root) { adding = false }
        }
    }

}

/// What the tab bar, the dropdowns and the "+" menu's lists show.
@MainActor
enum SessionTabs {
    /// The picked checkout's agents, an agent's worktree group in place
    /// (leader, then the agents opened inside its worktree).
    static func agents(root: RootProject, scope: WorktreeScope) -> [(session: TerminalSession, worktreeKey: String?)] {
        let choices = WorktreeChoices.choices(for: root)
        let resolved = WorktreeChoices.resolved(scope, in: choices)
        let agents = choices.first { $0.scope == resolved }?.agents ?? []
        var out: [(TerminalSession, String?)] = []
        for entry in WorktreeTeamGrouping.entries(for: agents) {
            switch entry {
            case .agent(let agent):
                out.append((agent, nil))
            case .worktree(let group):
                out.append((group.leader, group.path))
                out.append(contentsOf: group.members.map { ($0, group.path) })
            }
        }
        return out
    }

    /// The project's favorite terminals (`RootProject.favoriteTabs`), shown
    /// as tabs beside the agents instead of in the Terminals dropdown.
    static func favoriteShells(root: RootProject) -> [TerminalSession] {
        shells(in: root.children).filter { root.isFavoriteTab($0.id.uuidString) }
    }

    /// The project's favorite run configurations, likewise.
    static func favoriteRuns(root: RootProject, entries: [RunConfigEntry]) -> [RunConfigEntry] {
        entries.filter { root.isFavoriteTab(RootProject.runTabID($0.config.name)) }
    }

    /// Plain shells, depth first; agents live in the agents list.
    static func shells(in list: [TerminalSession]) -> [TerminalSession] {
        list.filter { !$0.isClaudeTerminal }.flatMap { [$0] + shells(in: $0.children) }
    }
}

// MARK: - Tabs

/// One tab's frame on the glass bar: a lifted platter when selected
/// (`segmentHighlight`), and a worktree agent underlined in its
/// worktree's color.
struct TabChrome<Content: View>: View {
    let isSelected: Bool
    var tint: Color? = nil
    let onTap: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) { content() }
                .padding(.horizontal, 11)
                .frame(height: 28)
                .frame(maxWidth: 220)
                .segmentHighlight(isSelected: isSelected, hovering: hovering)
                .overlay(alignment: .bottom) {
                    if let tint {
                        Capsule()
                            .fill(isSelected ? tint : tint.opacity(0.45))
                            .frame(height: 2)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A session's name, renamed in place on `SessionRename.begin`.
struct SessionTabTitle: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    @EnvironmentObject private var store: TerminalStore
    @State private var isRenaming = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Group {
            if isRenaming {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 80)
                    .focused($fieldFocused)
                    .onSubmit { commit() }
                    .onExitCommand { isRenaming = false }
                    .onAppear {
                        draft = session.customTitle ?? session.autoTitle
                        fieldFocused = true
                    }
                    .onChange(of: fieldFocused) { _, focused in
                        if !focused { commit() }
                    }
            } else {
                Text(session.displayTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
        // Primary on the floating bar's veil: secondary grey fell under
        // 4.5:1 over a dark backdrop.
        .foregroundStyle(Color.primary.opacity(isSelected ? 1 : 0.85))
        .onReceive(NotificationCenter.default.publisher(for: SessionRename.begin)) { note in
            guard (note.object as? TerminalSession.ID) == session.id else { return }
            isRenaming = true
        }
    }

    private func commit() {
        guard isRenaming else { return }
        SessionRename.commit(draft, to: session, store: store)
        isRenaming = false
    }
}

private struct AgentTab: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    let tint: Color?
    let worktreeKey: String?
    @ObservedObject var root: RootProject
    let actions: ProjectSpawnActions
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    var body: some View {
        // A video's agent works among its project's terminals (Video tab).
        let video = store.video(ofAgent: session)
        TabChrome(isSelected: isSelected, tint: tint, onTap: { state.selectTerminalSession(session.id) }) {
            AgentEngineLogo(session.engine.mark, size: 12)
                .frame(width: 14)
            if video != nil {
                Image(systemName: "film")
                    .scaledFont(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .accessibilityLabel("Video agent")
            }
            SessionTabTitle(session: session, isSelected: isSelected)
            HomeworkTabSymbol(session: session)
            if session.queuedMessageCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "tray.and.arrow.down")
                    Text("\(session.queuedMessageCount)")
                }
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            }
            if !session.promptQueue.isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    Text("\(session.promptQueue.count)")
                }
                .scaledFont(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .opacity(session.promptQueuePaused ? 0.5 : 1)
            }
            if session.isRunning {
                AgentActivityBadge(activity: session.activity, since: session.activitySince, onSelectedRow: false)
            }
            RunningDot(isRunning: session.isRunning)
        }
        .help(help)
        .contextMenu {
            if let video, FeatureSettings.shared.isOn(.video) {
                Button("Show in Video") {
                    VideoStudio.shared.reveal(video, in: root.id)
                    state.currentTab = .video
                }
                Divider()
            }
            AgentSessionMenuItems(
                session: session,
                currentColor: worktreeKey.map { root.worktreeColor(forPath: $0) },
                onFork: { actions.fork(session) },
                onCleanupWorktree: { actions.cleanupWorktree(of: session, worktreeKey: worktreeKey) },
                onSetWorktreeColor: { actions.setWorktreeColor($0, worktreeKey: worktreeKey) },
                onClose: { actions.close(session) }
            )
        }
    }

    private var help: String {
        var lines = [session.displayTitle, session.engine.label]
        if let video = store.video(ofAgent: session) { lines.append(video.isEmpty ? "The agent of a new video" : "The agent of the video \(video)") }
        if let branch = session.worktreeBranch { lines.append(branch) }
        return lines.joined(separator: "\n")
    }
}

struct RunningDot: View {
    let isRunning: Bool

    var body: some View {
        Circle()
            .fill(isRunning ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: 6, height: 6)
            .help(isRunning ? "Running" : "Paused")
    }
}
