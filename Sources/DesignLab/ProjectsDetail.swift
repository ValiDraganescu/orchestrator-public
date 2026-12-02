import AppKit
import SwiftUI
import OrchestratorUI

/// Projects tab's detail pane — the canvas for iterating on the
/// proposed Orchestrator sidebar redesign.
///
/// The real Orchestrator app today uses ONE NavigationSplitView
/// sidebar list, where each project is a top-level disclosure that
/// expands to eight sections: Terminals, Team, PRDs, Subagents, Slash
/// Commands, Runs, System Prompt, Video Studio. Selection in that
/// list drives the content pane; every entity has a 1:1 detail view
/// (TerminalDetail, PRDDetailView, RunConfigDetailView, ...).
///
/// **The proposal** is *not* a tab strip or a second navigator — that
/// would conflict with `selection-determines-content`. Instead we
/// split the existing sidebar into **two visual zones with different
/// densities**:
///
/// - **Live zone** (top, expanded by default): Terminals, Team, Runs.
/// - **Library zone** (bottom, collapsed by default, behind a quiet
///   divider): PRDs, Agents, Commands, System Prompt, Video Studio.
///
/// Selection still maps 1:1 to a detail view. Nothing about the
/// dispatch model changes — only the visual hierarchy of the tree.
struct ProjectsDetail: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        Group {
            if let project = currentProject {
                ProposedSidebarPreview(project: project)
            } else {
                EmptyState(
                    icon: "folder",
                    iconSize: 48,
                    iconColor: Color.secondary.opacity(0.5),
                    title: "Select a project"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppShellTokens.contentBackground, in: Rectangle())
    }

    private var currentProject: MockProject? {
        guard let id = state.selectedProject else { return nil }
        return MockProject.all.first { $0.id == id }
    }
}

// MARK: - Two-zone sidebar preview + content-pane stub

private struct ProposedSidebarPreview: View {
    let project: MockProject
    @State private var selection: SidebarItem = .terminal("orchestrator-2")
    @State private var terminalsExpanded = true
    @State private var teamExpanded = true
    @State private var agentsExpanded = false
    @State private var commandsExpanded = false
    @State private var infoMode: InfoMode = .channel
    @State private var focusedRunSession: String? = "dev-1"
    @State private var sessions: [RunSession] = mockRunSessions
    @State private var infoHeight: CGFloat = 220
    @State private var lastAction: String?
    @State private var inboxes: [String: [ChannelMessage]] = mockChannelInboxes
    @State private var searchQuery: String = ""
    @State private var mcpRefreshing = false

    var body: some View {
        HStack(spacing: 0) {
            sidebarPreview
                .frame(width: 280)
                .background(AppShellTokens.sidebarBackground, in: Rectangle())
            Divider()
            GeometryReader { geo in
                VStack(spacing: 0) {
                    ZStack(alignment: .bottomTrailing) {
                        contentStub
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(AppShellTokens.contentBackground, in: Rectangle())
                        if let action = lastAction {
                            ActionToast(text: action)
                                .padding(AppShellTokens.paddingL)
                                .transition(.opacity)
                        }
                    }
                    DragHandle(
                        height: $infoHeight,
                        minHeight: 80,
                        maxHeight: max(120, geo.size.height - 160)
                    )
                    infoPane
                        .frame(height: infoHeight)
                        .background(AppShellTokens.panelBackground, in: Rectangle())
                }
            }
            .onChange(of: lastAction) { _, value in
                guard value != nil else { return }
                ActionToast.scheduleDismiss(current: $lastAction)
            }
        }
    }

    // MARK: Sidebar preview

    private var sidebarPreview: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    projectHeader
                    SearchBar(placeholder: "Filter\u{2026}", text: $searchQuery)
                        .padding(.horizontal, 10)
                        .padding(.bottom, AppShellTokens.paddingS)
                    liveZone
                    libraryDivider
                    libraryZone
                    Spacer(minLength: AppShellTokens.paddingXXL)
                }
                .padding(.vertical, AppShellTokens.paddingM)
            }
            Divider()
            mcpStatusFooter
        }
    }

    private var mcpStatusFooter: some View {
        StatusFooter(
            dotColor: AppShellTokens.successDot,
            label: "MCP online",
            detail: "0ms"
        ) {
            IconButton(symbol: "doc.text.magnifyingglass", help: "Open MCP logs") {
                lastAction = "Open MCP logs"
            }
            RefreshButton(isRefreshing: mcpRefreshing, help: "Re-probe") {
                mcpRefreshing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    mcpRefreshing = false
                }
                lastAction = "Re-probe MCP"
            }
        }
    }

    private var projectHeader: some View {
        Button {
            selection = .none
        } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                BadgeIcon(icon: project.icon, size: 18)
                Text(project.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show project workspace")
        .contextMenu {
            Button("Rename\u{2026}") { lastAction = "Rename project" }
            Button("Reset Name") { lastAction = "Reset project name" }
            Divider()
            Button("New Terminal Here") { lastAction = "New Terminal in project" }
            Button("New Claude Code Terminal Here") { lastAction = "New Claude in project" }
            Button("New Worktree Claude Code Terminal\u{2026}") { lastAction = "New Worktree in project" }
            Divider()
            Menu("Open In") {
                Button("Finder") { lastAction = "Open in Finder" }
                Button("VS Code") { lastAction = "Open in VS Code" }
                Button("Xcode") { lastAction = "Open in Xcode" }
            }
            Divider()
            Button("Close Project", role: .destructive) { lastAction = "Close project" }
        }
    }

    private func matches(_ text: String) -> Bool {
        searchQuery.isEmpty || text.localizedCaseInsensitiveContains(searchQuery)
    }

    // MARK: Live zone

    private var liveZone: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            SidebarSection(
                title: "Terminals",
                icon: "terminal",
                style: .live,
                isExpanded: $terminalsExpanded,
                trailing: { newTerminalMenu }
            ) {
                if matches("orchestrator-2") {
                    row(.terminal("orchestrator-2"), icon: .symbol("terminal.fill"), label: "orchestrator-2")
                }
                if matches("logs") {
                    childRow(.terminal("orchestrator-2-logs"), label: "logs")
                }
            }
            SidebarSection(
                title: "Team",
                icon: "person.2",
                style: .live,
                isExpanded: $teamExpanded
            ) {
                if matches("orchestrator") {
                    row(.team("orchestrator"), icon: .symbol("sparkle"), label: "orchestrator", statusDot: AppShellTokens.successDot, badge: unreadCount("orchestrator"))
                }
                if matches("backend") {
                    row(.team("backend"), icon: .symbol("sparkle"), label: "backend", statusDot: AppShellTokens.successDot, badge: unreadCount("backend"))
                }
                if matches("frontend") {
                    row(.team("frontend"), icon: .symbol("sparkle"), label: "frontend", statusDot: AppShellTokens.mutedDot, badge: unreadCount("frontend"))
                }
                if matches("review") {
                    row(.team("review"), icon: .symbol("sparkle"), label: "review", statusDot: AppShellTokens.successDot, badge: unreadCount("review"))
                }
                if matches("runconfig") || matches("worktree") {
                    worktreeRow(.team("worktree/runconfig"), label: "runconfig", forkedFrom: "main")
                }
            }
        }
    }

    private var newTerminalMenu: some View {
        Menu {
            Button {
                lastAction = "New Terminal Here"
            } label: {
                Label("New Terminal Here", systemImage: "terminal")
            }
            Button {
                lastAction = "New Claude Code Terminal Here"
            } label: {
                Label("New Claude Code Terminal Here", systemImage: "sparkle")
            }
            Button {
                lastAction = "New Worktree Claude Code Terminal\u{2026}"
            } label: {
                Label("New Worktree Claude Code Terminal\u{2026}", systemImage: "arrow.triangle.branch")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New terminal\u{2026}")
    }

    // MARK: Library zone

    private var libraryDivider: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Text("LIBRARY")
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            Rectangle()
                .fill(Color.secondary.opacity(0.18))
                .frame(height: 0.5)
        }
        .padding(.horizontal, 10)
        .padding(.top, AppShellTokens.paddingL)
        .padding(.bottom, AppShellTokens.paddingXS)
    }

    private var libraryZone: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            // PRDs row reinstated as a baseline for DnD diagnosis vs the
            // production V2 surface. Mounts the Twin-Boards prototype's
            // `PRDKanbanBoard` (DesignLab/PRDKanbanPrototype/) — pure
            // in-memory mocks, drag-between-columns moves stage only on
            // the @State array. See handoff
            // `20260516-0058-kanban-prd-dnd-broken.md`.
            if matches("PRDs") {
                row(.prdKanban, icon: .symbol("rectangle.split.3x1"), label: "PRDs", tint: .secondary)
            }
            librarySection(
                title: "Agents",
                icon: "person.crop.circle.badge.checkmark",
                isExpanded: $agentsExpanded,
                count: 6
            ) {
                if matches("backend") {
                    row(.agent("backend"), icon: .symbol("person.crop.circle"), label: "backend")
                }
                if matches("frontend") {
                    row(.agent("frontend"), icon: .symbol("person.crop.circle"), label: "frontend", externallyModified: true)
                }
                if matches("review") {
                    row(.agent("review"), icon: .symbol("person.crop.circle"), label: "review")
                }
                if searchQuery.isEmpty {
                    row(.agentAction, icon: .symbol("plus.circle"), label: "New Subagent", tint: .secondary)
                }
            }
            librarySection(
                title: "Commands",
                icon: "terminal",
                isExpanded: $commandsExpanded,
                count: 3
            ) {
                if matches("/orc-commit") {
                    row(.command("/orc-commit"), icon: .symbol("terminal"), label: "/orc-commit")
                }
                if matches("/orc-pm") {
                    row(.command("/orc-pm"), icon: .symbol("terminal"), label: "/orc-pm")
                }
                if matches("/orc-to-prd") {
                    row(.command("/orc-to-prd"), icon: .symbol("terminal"), label: "/orc-to-prd", externallyModified: true)
                }
            }
            if matches("System Prompt") {
                row(.systemPrompt, icon: .symbol("text.alignleft"), label: "System Prompt", statusDot: AppShellTokens.successDot, tint: .secondary)
            }
        }
    }

    /// Library sections auto-expand when the user is searching, so
    /// matching rows surface even if the section was collapsed.
    private func librarySection<C: View>(
        title: String,
        icon: String,
        isExpanded: Binding<Bool>,
        count: Int,
        @ViewBuilder content: @escaping () -> C
    ) -> some View {
        let searching = !searchQuery.isEmpty
        let effective = Binding<Bool>(
            get: { searching ? true : isExpanded.wrappedValue },
            set: { isExpanded.wrappedValue = $0 }
        )
        return SidebarSection(
            title: title,
            icon: icon,
            style: .library,
            isExpanded: effective,
            count: count,
            content: content
        )
    }

    // MARK: Row factory

    private func row(
        _ item: SidebarItem,
        icon: SidebarRowIcon,
        label: String,
        statusDot: Color? = nil,
        badge: Int? = nil,
        tint: Color? = nil,
        externallyModified: Bool = false
    ) -> some View {
        SidebarRow(
            id: item,
            isSelected: selection == item,
            label: label,
            icon: icon,
            statusDot: statusDot,
            badge: badge,
            externallyModified: externallyModified,
            dragURL: dragURL(for: item),
            tint: tint,
            onTap: { selection = item },
            contextMenu: { menuItems(for: item, label: label) }
        )
    }

    private func dragURL(for item: SidebarItem) -> URL? {
        if case .prd(let title) = item {
            return URL(fileURLWithPath: "/tmp/designlab/\(title).md")
        }
        return nil
    }

    /// Indented child terminal row with a leading guide line.
    private func childRow(_ item: SidebarItem, label: String) -> some View {
        let isSelected = selection == item
        return Button {
            selection = item
        } label: {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 1)
                    .padding(.leading, 22)
                HStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "terminal")
                        .font(.system(size: 11))
                        .frame(width: 14)
                        .foregroundStyle(isSelected ? .white : .secondary)
                    Text(label)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                    Spacer()
                }
                .padding(.leading, AppShellTokens.paddingS)
            }
            .padding(.trailing, 10)
            .padding(.vertical, AppShellTokens.paddingXS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .padding(.leading, 28)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { menuItems(for: item, label: label) }
    }

    /// Worktree-rooted Claude row with a "from <base>" pill.
    private func worktreeRow(_ item: SidebarItem, label: String, forkedFrom: String) -> some View {
        SidebarRow(
            id: item,
            isSelected: selection == item,
            label: label,
            icon: .symbol("arrow.triangle.branch"),
            onTap: { selection = item },
            trailing: {
                Chip(label: "from \(forkedFrom)", color: .secondary, size: .compact)
            },
            contextMenu: {
                Button("Rename\u{2026}") { lastAction = "Rename worktree/\(label)" }
                Button("Reveal in Finder") { lastAction = "Reveal worktree/\(label)" }
                Divider()
                Button("Merge & Cleanup Worktree\u{2026}") { lastAction = "Merge & Cleanup worktree/\(label)" }
                Button("Delete Without Merging\u{2026}", role: .destructive) { lastAction = "Delete worktree/\(label)" }
                Divider()
                Button("Close", role: .destructive) { lastAction = "Close worktree/\(label)" }
            }
        )
    }

    /// Right-click menu items per sidebar entity. Matches the real
    /// app's `RootRow.swift` / `SessionRow.swift` / `PRDSection.swift`
    /// menus.
    @ViewBuilder
    private func menuItems(for item: SidebarItem, label: String) -> some View {
        switch item {
        case .none:
            EmptyView()
        case .terminal(let name):
            Button("Rename\u{2026}") { lastAction = "Rename \(name)" }
            Button("New Child Terminal") { lastAction = "New child of \(name)" }
            Button("Reset Name") { lastAction = "Reset name on \(name)" }
            Divider()
            Button("Close", role: .destructive) { lastAction = "Close \(name)" }
        case .team(let name):
            Button("Rename\u{2026}") { lastAction = "Rename \(name)" }
            Button("Send Message\u{2026}") { lastAction = "Send to \(name)" }
            Divider()
            Button("Close", role: .destructive) { lastAction = "Close \(name)" }
        case .prd(let title):
            Button("Move to Done") { lastAction = "Move to Done: \(title)" }
            Button("Reveal in Finder") { lastAction = "Reveal: \(title)" }
            Divider()
            Button("Delete", role: .destructive) { lastAction = "Delete PRD: \(title)" }
        case .prdKanban:
            EmptyView()
        case .agent(let name):
            Button("Reveal in Finder") { lastAction = "Reveal agent: \(name)" }
            Button("Restore Default") { lastAction = "Restore default agent: \(name)" }
            Divider()
            Button("Delete", role: .destructive) { lastAction = "Delete agent: \(name)" }
        case .agentAction:
            Button("New Subagent\u{2026}") { lastAction = "New subagent" }
        case .command(let name):
            Button("Reveal in Finder") { lastAction = "Reveal command: \(name)" }
            Button("Restore Default") { lastAction = "Restore default command: \(name)" }
            Divider()
            Button("Delete", role: .destructive) { lastAction = "Delete command: \(name)" }
        case .systemPrompt:
            Button("Reveal in Finder") { lastAction = "Reveal System Prompt" }
            Button("Reset to Default") { lastAction = "Reset System Prompt" }
        }
    }

    // MARK: Content stub — mimics the real router

    @ViewBuilder
    private var contentStub: some View {
        switch selection {
        case .none: EmptyProjectView(onSpawn: { lastAction = $0 })
        case .terminal(let name): MockTerminal(name: name)
        case .team(let name): MockTeamChannel(name: name)
        case .prd(let title): MockMarkdownDoc(title: title, kind: "PRD")
        case .prdKanban: PRDKanbanBoard()
        case .agent(let name): MockMarkdownDoc(title: name, kind: "Subagent")
        case .agentAction: MockMarkdownDoc(title: "New Subagent", kind: "Form")
        case .command(let name): MockMarkdownDoc(title: name, kind: "Slash Command")
        case .systemPrompt: MockMarkdownDoc(title: "System Prompt", kind: "Markdown")
        }
    }

    // MARK: Info pane

    private var infoPane: some View {
        VStack(spacing: 0) {
            infoPaneHeader
            Divider()
            Group {
                switch infoMode {
                case .channel: channelPane
                case .runs: runSessionsPane
                }
            }
        }
    }

    private var infoPaneHeader: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ForEach(InfoMode.allCases, id: \.self) { mode in
                Button {
                    infoMode = mode
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode == .channel ? "bubble.left.and.bubble.right" : "play.rectangle")
                            .font(.system(size: 10))
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: infoMode == mode ? .semibold : .regular))
                        if mode == .runs {
                            Text("\(runningCount)")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, AppShellTokens.paddingXS)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(runningCount > 0 ? Color.green.opacity(0.5) : Color.secondary.opacity(0.2))
                                )
                                .foregroundStyle(.white)
                        }
                    }
                    .foregroundStyle(infoMode == mode ? Color.primary : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                            .fill(infoMode == mode ? Color.primary.opacity(0.08) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if infoMode == .channel {
                Text(currentChannelLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var runningCount: Int {
        sessions.filter { $0.status == .running }.count
    }

    private var currentChannelLabel: String {
        switch selection {
        case .team(let name): return "\(name) \u{00B7} inter-agent"
        default: return "project \u{00B7} inter-agent"
        }
    }

    // MARK: Channel

    private var channelPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
                    if currentInbox.isEmpty {
                        emptyChannelHint
                    } else {
                        ForEach(currentInbox) { msg in
                            channelLine(msg)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: currentChannelKey, initial: true) { _, _ in
            markCurrentChannelRead()
        }
    }

    private var emptyChannelHint: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            Text("No channel traffic yet")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Channel shows inter-agent messages \u{2014} `send_message`, `send_agent_message`, task results. To talk to an agent yourself, type into its terminal in the work area above.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var currentChannelKey: String {
        if case .team(let name) = selection { return name }
        return "orchestrator"
    }

    private var currentInbox: [ChannelMessage] {
        inboxes[currentChannelKey] ?? []
    }

    private func markCurrentChannelRead() {
        let key = currentChannelKey
        guard var messages = inboxes[key] else { return }
        guard messages.contains(where: { $0.unread }) else { return }
        for i in messages.indices { messages[i].unread = false }
        inboxes[key] = messages
    }

    private func channelLine(_ msg: ChannelMessage) -> some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
            Rectangle()
                .fill(msg.unread ? Color.accentColor : Color.clear)
                .frame(width: 2)
            Text(msg.from)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .leading)
            Text(msg.text)
                .font(.system(size: 12, weight: msg.unread ? .medium : .regular))
                .foregroundStyle(msg.unread ? Color.primary : Color.secondary.opacity(0.9))
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func unreadCount(_ agent: String) -> Int? {
        let n = (inboxes[agent] ?? []).filter(\.unread).count
        return n > 0 ? n : nil
    }

    // MARK: Run Sessions

    private var runSessionsPane: some View {
        HStack(spacing: 0) {
            sessionsList
                .frame(width: 200)
                .background(Color.primary.opacity(0.03), in: Rectangle())
            Divider()
            sessionOutput
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sessionsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if sessions.isEmpty {
                    Text("No active runs")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
                ForEach(sessions) { session in
                    sessionRow(session)
                }
            }
            .padding(.vertical, AppShellTokens.paddingS)
        }
    }

    private func sessionRow(_ session: RunSession) -> some View {
        let isFocused = focusedRunSession == session.id
        return Button {
            focusedRunSession = session.id
        } label: {
            HStack(spacing: AppShellTokens.paddingS) {
                statusDot(session.status)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.configName)
                        .font(.system(size: 12, weight: isFocused ? .semibold : .regular, design: .monospaced))
                    Text("\(statusLabel(session.status)) \u{00B7} \(session.startedAt)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    toggle(session)
                } label: {
                    Image(systemName: session.status == .running ? "stop.fill" : "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundStyle(session.status == .running ? .red : .secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(session.status == .running ? "Stop" : "Restart")
                Button {
                    dismiss(session)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isFocused ? Color.primary.opacity(0.10) : Color.clear)
            )
            .padding(.horizontal, AppShellTokens.paddingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if session.status == .running {
                Button("Stop") { toggle(session) }
            } else {
                Button("Restart") { toggle(session) }
            }
            Button("Reveal Config") { lastAction = "Reveal \(session.configName)" }
            Button("Edit Configuration\u{2026}") { lastAction = "Edit \(session.configName)" }
            Divider()
            Button("Dismiss", role: .destructive) { dismiss(session) }
        }
    }

    private func statusDot(_ status: RunSession.Status) -> some View {
        let color: Color = {
            switch status {
            case .running: return .green
            case .succeeded: return .gray
            case .failed: return .red
            }
        }()
        return Circle().fill(color).frame(width: 7, height: 7)
    }

    private func statusLabel(_ status: RunSession.Status) -> String {
        switch status {
        case .running: return "Running"
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        }
    }

    private var sessionOutput: some View {
        Group {
            if let id = focusedRunSession, let session = sessions.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(session.configName)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        Text("\u{00B7}").foregroundStyle(.tertiary)
                        Text(statusLabel(session.status))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, AppShellTokens.paddingXS)
                    .background(Color.primary.opacity(0.03), in: Rectangle())
                    .overlay(Divider(), alignment: .bottom)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(session.output.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(line.contains("FAIL") || line.contains("Expected") ? .red : (line.contains("\u{2713}") || line.contains("complete") ? .green : .primary))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                }
            } else {
                Text("Select a session")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func toggle(_ session: RunSession) {
        guard let i = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        if sessions[i].status == .running {
            sessions[i].status = .succeeded
        } else {
            sessions[i].status = .running
        }
    }

    private func dismiss(_ session: RunSession) {
        sessions.removeAll { $0.id == session.id }
        if focusedRunSession == session.id {
            focusedRunSession = sessions.first?.id
        }
    }
}

// MARK: - Sidebar item id

private enum SidebarItem: Hashable {
    case none
    case terminal(String)
    case team(String)
    case prd(String)
    /// Mounts the Twin-Boards prototype kanban (PRD + Task boards) as
    /// the detail pane. Reinstated for DnD diagnosis vs the production
    /// V2 surface — see handoff `20260516-0058-kanban-prd-dnd-broken.md`.
    case prdKanban
    case agent(String)
    case agentAction
    case command(String)
    case systemPrompt
}

private enum InfoMode: String, CaseIterable, Hashable {
    case channel = "Channel"
    case runs = "Run Sessions"
}

private struct RunSession: Identifiable, Hashable {
    enum Status { case running, succeeded, failed }
    let id: String
    let configName: String
    let startedAt: String
    var status: Status
    let output: [String]
}

private let mockRunSessions: [RunSession] = [
    RunSession(
        id: "dev-1",
        configName: "dev",
        startedAt: "12:42",
        status: .running,
        output: [
            "$ pnpm run dev",
            "\u{25B2} Next.js 14.2.7",
            "  - Local:        http://localhost:3000",
            "  - Network:      http://192.168.1.42:3000",
            "\u{2713} Ready in 1.2s",
            "\u{25CB} Compiling /api/sessions ...",
            "\u{2713} Compiled /api/sessions in 412ms (834 modules)"
        ]
    ),
    RunSession(
        id: "test-1",
        configName: "test",
        startedAt: "12:44",
        status: .running,
        output: [
            "$ pnpm test --watch",
            "PASS  src/lib/auth.test.ts (4 tests)",
            "PASS  src/lib/runs.test.ts (12 tests)",
            "FAIL  src/lib/keychain.test.ts",
            "  \u{00B7} saveMasterPassword: upserts existing item",
            "    Expected status: errSecSuccess, got: -25299",
            "watching for changes\u{2026}"
        ]
    ),
    RunSession(
        id: "build-1",
        configName: "build",
        startedAt: "12:46",
        status: .succeeded,
        output: [
            "$ swift build -c release",
            "[1/12] Compiling OrchestratorUI AppShellLayout.swift",
            "[7/12] Compiling DesignLab DesignLabContentView.swift",
            "[12/12] Linking DesignLab",
            "Build complete! (3.97s)"
        ]
    )
]

private struct ChannelMessage: Identifiable, Hashable {
    let id: UUID
    let from: String
    let text: String
    var unread: Bool

    init(from: String, text: String, unread: Bool = false) {
        self.id = UUID()
        self.from = from
        self.text = text
        self.unread = unread
    }
}

private let mockChannelInboxes: [String: [ChannelMessage]] = [
    "orchestrator": [
        ChannelMessage(from: "orchestrator", text: "task: implement run-config toolbar \u{2192} backend"),
        ChannelMessage(from: "backend", text: "ack \u{2014} started"),
        ChannelMessage(from: "review", text: "result: toolbar passes review", unread: true),
        ChannelMessage(from: "qa", text: "result: run/stop transitions verified", unread: true)
    ],
    "backend": [
        ChannelMessage(from: "orchestrator", text: "task: wire .orchestrator/runs/*.json persistence"),
        ChannelMessage(from: "backend", text: "ack \u{2014} task accepted"),
        ChannelMessage(from: "backend", text: "result: RunConfigStore.validateName landed"),
        ChannelMessage(from: "orchestrator", text: "interrupt: pause on the migration commit")
    ],
    "frontend": [
        ChannelMessage(from: "orchestrator", text: "task: drop bottom-bar tabs \u{2192} topLeading slot"),
        ChannelMessage(from: "frontend", text: "ack \u{2014} task accepted"),
        ChannelMessage(from: "frontend", text: "result: AppShellTabsBar bottom usage removed"),
        ChannelMessage(from: "review", text: "looks good \u{2014} approving")
    ],
    "review": [
        ChannelMessage(from: "orchestrator", text: "task: second-pass review on the toolbar"),
        ChannelMessage(from: "review", text: "ack \u{2014} task accepted"),
        ChannelMessage(from: "review", text: "result: two nits inline; otherwise LGTM", unread: true)
    ],
    "worktree/runconfig": [
        ChannelMessage(from: "orchestrator", text: "spawned: worktree from main"),
        ChannelMessage(from: "worktree/runconfig", text: "init: ProjectInitializer seeded .mcp.json + .claude/"),
        ChannelMessage(from: "worktree/runconfig", text: "ready \u{2014} awaiting task"),
        ChannelMessage(from: "orchestrator", text: "task: implement .orchestrator/runs/*.json persistence")
    ]
]

// MARK: - Content stubs

private struct MockTerminal: View {
    let name: String
    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: name, kind: "Terminal")
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                Text("$ swift run DesignLab")
                    .font(.system(size: 11, design: .monospaced))
                Text("Building for debugging\u{2026}")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("Build complete! (1.42s)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.green)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(AppShellTokens.paddingL)
        }
    }
}

private struct MockTeamChannel: View {
    let name: String
    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: name, kind: "Team agent \u{00B7} PTY")
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: 0) {
                    Text("> ")
                        .foregroundStyle(.secondary)
                    Text("How can I help with the design system today?")
                }
                .font(.system(size: 11, design: .monospaced))
                Text("(awaiting input)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(AppShellTokens.paddingL)
        }
    }
}

/// Empty workspace state — shown when nothing is selected. Uses the
/// shared `EmptyState` primitive with three spawn CTAs.
private struct EmptyProjectView: View {
    var onSpawn: (String) -> Void

    var body: some View {
        EmptyState(
            icon: "sparkles.rectangle.stack",
            iconSize: 44,
            iconColor: Color.secondary.opacity(0.5),
            title: "Project workspace",
            message: "No terminal, agent, or document is selected. Start a session below or pick something from the sidebar."
        ) {
            HStack(spacing: AppShellTokens.paddingL) {
                SpawnTile(label: "New Terminal", icon: "terminal", shortcut: "\u{2318}T") {
                    onSpawn("New Terminal Here")
                }
                SpawnTile(label: "New Claude Code Terminal", icon: "sparkle", shortcut: "\u{2318}\u{21E7}T") {
                    onSpawn("New Claude Code Terminal Here")
                }
                SpawnTile(label: "New Worktree\u{2026}", icon: "arrow.triangle.branch") {
                    onSpawn("New Worktree Claude Code Terminal")
                }
            }
        }
    }
}

private struct MockMarkdownDoc: View {
    let title: String
    let kind: String
    var body: some View {
        VStack(spacing: 0) {
            stubHeader(label: title, kind: kind)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3).bold()
                Text("This is a placeholder for the \(kind) detail view that the real Orchestrator app renders when this entity is selected. The two-zone sidebar redesign does not change which detail view is shown \u{2014} only how the entity is discovered in the tree.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                Divider().padding(.vertical, AppShellTokens.paddingXS)
                Text("# Heading").font(.system(size: 13, design: .monospaced))
                Text("Body paragraph rendered through the project's existing MarkdownRenderer.").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(AppShellTokens.paddingXL)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private func stubHeader(label: String, kind: String) -> some View {
    HStack {
        Text(label).font(.system(size: 12, weight: .semibold))
        Text("\u{00B7}").foregroundStyle(.tertiary)
        Text(kind).font(.system(size: 12)).foregroundStyle(.secondary)
        Spacer()
    }
    .padding(.horizontal, AppShellTokens.paddingL)
    .padding(.vertical, AppShellTokens.paddingS)
    .background(AppShellTokens.dividerOverlay, in: Rectangle())
    .overlay(Divider(), alignment: .bottom)
}

// MARK: - Badge helper

private struct BadgeIcon: View {
    let icon: RunConfigIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size * 0.55, weight: .semibold))
                .frame(width: size, height: size)
        case .badge(let letter, let color):
            LetterBadge(letter: letter, color: color, size: size)
        }
    }
}
