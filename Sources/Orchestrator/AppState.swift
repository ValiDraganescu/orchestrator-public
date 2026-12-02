import Foundation
import SwiftUI
import OrchestratorCore
import OrchestratorPasswordManager
import OrchestratorSyntax

/// One window's navigation: its tab, the project it shows, its sheet
/// targets. Each `OrchestratorWindow` owns one, so two windows can show
/// different projects; app-wide code reaches them via `WindowStates`.
///
/// All `@Published` mutations happen via user interaction (button taps,
/// list selection changes) — never from a view body. See CLAUDE.md
/// "Render-cycle safety".
@MainActor
final class AppState: ObservableObject {
    @Published var currentTab: AppTab = .projects {
        didSet {
            if oldValue != currentTab { PerfTrace.interaction("tab", "\(oldValue.rawValue)→\(currentTab.rawValue)") }
        }
    }

    /// The bottom strip's order — the user drags tabs around; ⌘1…⌘9
    /// follow it. Persisted in `UserDefaults` (`appTabOrder`), cleaned by
    /// `AppTabOrder.normalized` so a tab added in a later build shows up.
    @Published private(set) var tabOrder: [AppTab] = AppState.loadTabOrder()

    private static let tabOrderKey = "appTabOrder"
    private static var defaultTabOrder: [String] { AppTab.allCases.map(\.rawValue) }

    private static func loadTabOrder() -> [AppTab] {
        let saved = UserDefaults.standard.stringArray(forKey: tabOrderKey) ?? []
        return AppTabOrder.normalized(saved: saved, all: defaultTabOrder).compactMap(AppTab.init(rawValue:))
    }

    var isDefaultTabOrder: Bool { tabOrder.map(\.rawValue) == Self.defaultTabOrder }

    /// Drag / Move Left / Move Right: `tab` ends up at `index`.
    func moveTab(_ tab: AppTab, to index: Int) {
        let moved = AppTabOrder.moving(tab.rawValue, to: index, in: tabOrder.map(\.rawValue))
        setTabOrder(moved.compactMap(AppTab.init(rawValue:)))
    }

    func resetTabOrder() {
        setTabOrder(AppTab.allCases)
    }

    /// The order is app-wide: every open window takes it.
    private func setTabOrder(_ order: [AppTab]) {
        guard order != tabOrder else { return }
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Self.tabOrderKey)
        for state in WindowStates.shared.all + [self] where state.tabOrder != order {
            state.tabOrder = order
        }
    }

    // MARK: Sidebar tabs

    /// The sidebar tabs (Projects, Notes, Passwords) whose sidebar the
    /// user collapsed. They share one split view (`ContentView`), so each
    /// tab's shown / collapsed state is kept here and swapped in on tab
    /// switch. Persisted in `UserDefaults` (`collapsedSidebarTabs`).
    @Published private(set) var collapsedSidebarTabs: Set<AppTab> = AppState.loadCollapsedSidebarTabs()

    private static let collapsedSidebarTabsKey = "collapsedSidebarTabs"

    private static func loadCollapsedSidebarTabs() -> Set<AppTab> {
        Set((UserDefaults.standard.stringArray(forKey: collapsedSidebarTabsKey) ?? []).compactMap(AppTab.init(rawValue:)))
    }

    func setSidebarCollapsed(_ collapsed: Bool, for tab: AppTab) {
        var tabs = collapsedSidebarTabs
        if collapsed { tabs.insert(tab) } else { tabs.remove(tab) }
        guard tabs != collapsedSidebarTabs else { return }
        collapsedSidebarTabs = tabs
        UserDefaults.standard.set(tabs.map(\.rawValue).sorted(), forKey: Self.collapsedSidebarTabsKey)
    }

    /// Sidebar widths the user dragged (`SidebarResizeHandle`), keyed by
    /// `ContentView`'s width key: the tab, and for Projects Workspace vs
    /// Files, so a wide file tree doesn't widen the Team list. Missing →
    /// the tab's ideal width. Persisted in `UserDefaults` when a drag ends.
    @Published private(set) var sidebarWidths: [String: CGFloat] = AppState.loadSidebarWidths()

    private static let sidebarWidthsKey = "sidebarWidths"

    private static func loadSidebarWidths() -> [String: CGFloat] {
        let raw = UserDefaults.standard.dictionary(forKey: sidebarWidthsKey) as? [String: Double] ?? [:]
        return raw.mapValues { CGFloat($0) }
    }

    func setSidebarWidth(_ width: CGFloat, for key: String) {
        guard sidebarWidths[key] != width else { return }
        sidebarWidths[key] = width
    }

    func saveSidebarWidths() {
        UserDefaults.standard.set(sidebarWidths.mapValues { Double($0) }, forKey: Self.sidebarWidthsKey)
    }

    // MARK: Projects screen
    //
    // Navigation state belongs to the place (CLAUDE.md): there is no
    // global "selected terminal". Each project's selection, Team worktree
    // scope and Workspace/Files mode live on its `RootProject.navigation`;
    // the accessors below read and write the *current* project's record
    // and publish through this object. Switching project therefore can't
    // clobber another project's state, and coming back restores it.

    /// The store whose `RootProject`s hold each project's navigation. Bound
    /// once at launch by `bind(store:)`.
    private weak var store: TerminalStore?

    /// ID of the project the Projects tab shows. Persisted via
    /// `TerminalStore.selectedProjectID`. Change it through `selectRoot`.
    @Published private(set) var selectedRootID: RootProject.ID? = nil

    /// Attach the store after `store.load()` and reopen the project the
    /// last session showed (or the first one).
    func bind(store: TerminalStore) {
        self.store = store
        let restored = store.selectedProjectID.flatMap { store.findRoot($0) }
        selectedRootID = (restored ?? store.orderedRoots.first)?.id
    }

    private var currentRoot: RootProject? {
        guard let id = selectedRootID else { return nil }
        return store?.findRoot(id)
    }

    /// The current project's navigation record (defaults when none).
    var navigation: ProjectNavigation { currentRoot?.navigation ?? ProjectNavigation() }

    /// Mutate the current project's navigation, publish, persist.
    private func updateNavigation(_ change: (inout ProjectNavigation) -> Void) {
        guard let root = currentRoot else { return }
        var nav = root.navigation
        change(&nav)
        guard nav != root.navigation else { return }
        objectWillChange.send()
        root.navigation = nav
        store?.scheduleSave()
    }

    /// The selected terminal / agent in the current project. Setting it
    /// clears any library / run-config selection, and widens the Team
    /// worktree scope if the session isn't visible under it.
    var selectedSessionID: TerminalSession.ID? {
        get { navigation.sessionID }
        set { selectTerminalSession(newValue) }
    }

    /// Library zone selection of the current project.
    var selectedLibraryItem: LibrarySelection? {
        guard let root = currentRoot else { return nil }
        switch root.navigation.selection {
        case .systemPrompt: return .systemPrompt(projectPath: root.cwd)
        case .security: return .security(projectPath: root.cwd)
        case .databases: return .databases(projectPath: root.cwd)
        default: return nil
        }
    }

    /// The docs page open on the left of the current project's content pane, beside the
    /// selection (`ProjectNavigation.docsPage`).
    var docsPageItem: LibrarySelection? {
        guard let root = currentRoot else { return nil }
        switch root.navigation.docsPage {
        case .features: return .features(projectPath: root.cwd)
        case .knowledge: return .knowledge(projectPath: root.cwd)
        case .issues: return .issues(projectPath: root.cwd)
        case .projectTree: return .projectTree(projectPath: root.cwd)
        case nil: return nil
        }
    }

    /// Closes the docs page on the left; the open file, if any, shows again.
    func closeDocsPage() {
        guard currentRoot?.navigation.docsPage != nil else { return }
        updateNavigation { $0.docsPage = nil }
    }

    /// Selected run config (by name) of the current project.
    var selectedRunConfigName: String? {
        if case .runConfig(let name) = navigation.selection { return name }
        return nil
    }

    /// The current project's picked checkout (`WorktreePicker`).
    var worktreeScope: WorktreeScope {
        get { navigation.worktreeScope }
        set { selectWorktreeScope(newValue) }
    }

    /// The checkout Runs act on: the picked worktree; nil for the main
    /// checkout.
    var runCheckout: String? {
        if case .worktree(let path) = worktreeScope { return path }
        return nil
    }

    /// Tree or Changes inside the current project's Files mode.
    var filesView: FilesView {
        get { navigation.filesView }
        set { updateNavigation { $0.filesView = newValue } }
    }

    /// The side of the current project's file / terminal split that is
    /// collapsed; nil = both showing.
    var collapsedContentPane: ContentPane? {
        get { navigation.collapsedPane }
        set { updateNavigation { $0.collapsedPane = newValue } }
    }

    /// Collapse `pane`, or expand it when it is the collapsed one.
    /// Collapsing one side expands the other: only one is ever folded.
    func toggleContentPane(_ pane: ContentPane) {
        PerfTrace.interaction("fold", "\(pane)")
        if let foldHandler {
            foldHandler(pane)
            return
        }
        collapsedContentPane = collapsedContentPane == pane ? nil : pane
    }

    /// Set by the mounted `FilesTerminalSplit`: it folds on screen
    /// first and writes `collapsedContentPane` once the animation is over,
    /// because that write re-renders every view observing `AppState` and
    /// held the first frame of the slide back by 30–47ms. Plain property:
    /// setting it publishes nothing.
    var foldHandler: ((ContentPane) -> Void)?

    /// The file viewer's share of the current project's split; nil = half.
    var filesPaneFraction: Double? {
        get { navigation.filesFraction }
        set { updateNavigation { $0.filesFraction = newValue } }
    }

    /// Per-project view state that isn't worth persisting (filter text,
    /// section expansion, file tree, info-pane tab). One object per
    /// project for the app's lifetime, so it too survives switching.
    /// Plain cache: resolving an entry publishes nothing (body-safe).
    private var workspaces: [RootProject.ID: ProjectWorkspaceUI] = [:]

    func workspace(for root: RootProject) -> ProjectWorkspaceUI {
        if let ws = workspaces[root.id] { return ws }
        let ws = ProjectWorkspaceUI()
        workspaces[root.id] = ws
        return ws
    }

    /// ⇧⇧ / View ▸ Search Everywhere: open or close the popup over the
    /// current project (Projects tab only).
    func toggleSearchEverywhere() {
        guard currentTab == .projects, let root = currentRoot else { return }
        let workspace = workspace(for: root)
        workspace.searchOpen.toggle()
        if workspace.searchOpen { workspace.scratchOpen = false }
    }

    /// ⌥⌘N / File ▸ New Scratch File: open or close the language popup
    /// over the current project, bringing the Projects tab forward.
    func toggleNewScratch() {
        guard let root = currentRoot else { return }
        let workspace = workspace(for: root)
        if currentTab != .projects {
            currentTab = .projects
            workspace.scratchOpen = true
        } else {
            workspace.scratchOpen.toggle()
        }
        if workspace.scratchOpen { workspace.searchOpen = false }
    }

    /// Finder's Open With ▸ Orchestrator (`ExternalFileOpens`): the file
    /// opens in the current project's file viewer the way a scratch does,
    /// edited in place (a file inside the checkout is revealed in its tree,
    /// any other opens without a row). False when no project is open.
    @discardableResult
    func openExternalFile(_ path: String) -> Bool {
        guard let root = currentRoot else { return false }
        currentTab = .projects
        let workspace = workspace(for: root)
        workspace.scratchOpen = false
        workspace.searchOpen = false
        if collapsedContentPane == .files { collapsedContentPane = nil }
        let checkout = WorktreeChoices.filesRoot(for: root, scope: worktreeScope)
        workspace.fileTree(for: checkout).show(EditorJump(path: path))
        return true
    }

    var hasCurrentRoot: Bool { currentRoot != nil }

    /// Drives the run-config new/edit sheet. Hoisted on
    /// `ProjectsDetail` so `.sheet(item:)` lives on a stable parent
    /// (CLAUDE.md "Sheet hoisting").
    @Published var runConfigEditTarget: RunConfigEditTarget? = nil

    /// Drives the "New worktree" sheet. Hoisted on `ProjectsDetail`.
    /// `RootProject` is already `Identifiable` (UUID id), so it slots
    /// directly into `.sheet(item:)`.
    @Published var worktreeSpawnTarget: RootProject? = nil
    /// The "+" menu's engine / model / effort for that sheet (nil = the
    /// last configuration used). Cleared when the sheet closes.
    @Published var worktreeSpawnLaunch: AgentLaunchConfig? = nil

    /// Drives the "New Agent…" sheet (engine, preset, model, checkout).
    /// Hoisted on `ProjectsDetail`.
    @Published var newAgentTarget: NewAgentTarget? = nil

    /// Drives the project's "Environment Sets" sheet. Hoisted on
    /// `ProjectsDetail`.
    @Published var envSetsTarget: RootProject? = nil

    // MARK: Security tab

    /// The Security tab's navigation in this window (scope, selection per
    /// scope, search, filters) and the rows it loaded. Per window; the data
    /// behind it is the app-wide `SecurityStore`.
    let security = SecurityTabUIState()
    /// The Weather tab's search, preview, map and day details in this window.
    let weather = WeatherTabUIState()

    /// Drives the Ignore… sheet of a finding (Security tab and Project ▸
    /// Security alike). Hoisted on `ContentView`.
    @Published var securityIgnoreTarget: SecurityIgnoreTarget? = nil

    /// An on-demand field report that would exceed today's budget asks
    /// first. Hoisted on `ContentView`.
    @Published var securityBudgetPrompt: SecurityBudgetPrompt? = nil

    /// Drives the "Worktree cleanup" sheet. Hoisted on `ProjectsDetail`.
    /// `WorktreeCleanupTarget` is `Identifiable` — see
    /// `OrchestratorCore.WorktreeCleanupTarget`.
    @Published var worktreeCleanupTarget: WorktreeCleanupTarget? = nil

    /// True while the Projects content pane shows the treemap instead of
    /// the live content (terminal / runs). App-wide, deliberately NOT
    /// persisted — the treemap is a look, not a mode you come back to.
    ///
    /// Only ever written from user-action paths: the `TerminalDetail`
    /// toolbar button, the pane's own header button (both carry ⌥⌘T),
    /// the empty-project view's Treemap tile, and `selectLibraryItem(_:)`
    /// below. Never from a view body — CLAUDE.md "Render-cycle safety".
    @Published var treemapVisible: Bool = false

    /// Per-project treemap models (tree, zoom root, scanner cache), kept
    /// for the life of the app so switching project or toggling the pane
    /// never loses a scan. Plain `let` — `TreemapStore` publishes nothing,
    /// so resolving a model doesn't invalidate any view.
    let treemap = TreemapStore()

    /// The single selected-root mutation chokepoint (PRD_28 TASK_2).
    /// Every path that changes which `RootProject` is selected — the
    /// sidebar `List` binding, the "project already open" switch, and
    /// the post-`addRoot` auto-select — routes through here so the
    /// usage-count signal is never under-reported.
    ///
    /// The increment decision is the pure `shouldCountProjectSwitch`:
    /// a switch to a *different* project counts; a no-op re-select of
    /// the same id does not; the post-`addRoot` auto-select
    /// (`isPostAddRoot: true`) does not.
    ///
    /// Render-cycle-safe: called only from user-action paths (a `List`
    /// selection change, an `NSOpenPanel` completion), never from a
    /// `View.body` — see CLAUDE.md "Render-cycle safety".
    func selectRoot(
        _ newValue: RootProject.ID?,
        isPostAddRoot: Bool = false,
        store: TerminalStore
    ) {
        if shouldCountProjectSwitch(
            priorSelection: selectedRootID,
            newSelection: newValue,
            isPostAddRoot: isPostAddRoot
        ), let newValue {
            store.recordProjectSelection(newValue)
        }
        if self.store == nil { self.store = store }
        guard newValue != selectedRootID else { return }
        PerfTrace.interaction("project", newValue.flatMap { store.findRoot($0)?.displayTitle } ?? "-")
        // Nothing to save on the way out: the outgoing project's state is
        // already on its own `RootProject.navigation`.
        selectedRootID = newValue
        store.selectedProjectID = newValue
        store.scheduleSave()
    }

    /// Switch to a run config. Replaces the project's selection.
    func selectRunConfig(_ name: String?) {
        updateNavigation { nav in
            if let name {
                nav.selection = .runConfig(name)
            } else if case .runConfig = nav.selection {
                nav.selection = nil
            }
        }
    }

    /// Switch to a terminal session in the current project. Replaces the
    /// project's selection; if the picked checkout isn't the agent's, the
    /// scope follows it so its tab shows.
    func selectTerminalSession(_ id: TerminalSession.ID?) {
        let root = currentRoot
        let session = id.flatMap { store?.findSession($0) }
        // A Library agent never takes the content pane: reveal it where it
        // lives (the DB agent: Databases with its panel open).
        if let root, let session, session.isLibraryAgent {
            selectLibraryItem(.databases(projectPath: root.cwd))
            DatabaseWiring.showAgentPanel(projectID: root.id)
            return
        }
        if id != navigation.sessionID { PerfTrace.interaction("terminal", session?.displayTitle ?? "-") }
        updateNavigation { nav in
            guard let id else {
                if case .session = nav.selection { nav.selection = nil }
                return
            }
            nav.selection = .session(id)
            if let root, let session, session.isClaudeTerminal {
                let keys = WorktreeTeamGrouping.worktreeKeys(in: root)
                let own = WorktreeScope.of(session, keys: keys, rootPath: root.cwd)
                if !nav.worktreeScope.includes(session, keys: keys, rootPath: root.cwd) {
                    nav.worktreeScope = own
                }
                nav.lastAgents[nav.worktreeScope] = id
                nav.lastAgents[own] = id
            }
        }
    }

    /// Pick the current project's checkout. While an
    /// agent is showing, the content follows to the agent last opened in
    /// that checkout (else its first agent, else the checkout's empty
    /// screen); a run, library item or plain terminal stays put.
    func selectWorktreeScope(_ scope: WorktreeScope) {
        let root = currentRoot
        PerfTrace.interaction("worktree", "\(scope)")
        updateNavigation { nav in
            nav.worktreeScope = scope
            guard let root else { return }
            if let id = nav.sessionID, let shown = store?.findSession(id), !shown.isClaudeTerminal { return }
            guard nav.selection == nil || nav.sessionID != nil else { return }
            let keys = WorktreeTeamGrouping.worktreeKeys(in: root)
            let agents = root.workspaceAgents.filter { scope.includes($0, keys: keys, rootPath: root.cwd) }
            if let last = nav.lastAgents[scope], agents.contains(where: { $0.id == last }) {
                nav.selection = .session(last)
            } else if let id = nav.sessionID, agents.contains(where: { $0.id == id }) {
                nav.lastAgents[scope] = id
            } else if let first = agents.first {
                nav.selection = .session(first.id)
                nav.lastAgents[scope] = first.id
            } else {
                // No agent in this checkout: its empty screen, not another
                // checkout's agent (that one is remembered in `lastAgents`).
                nav.selection = nil
            }
        }
    }

    /// Switch to a library item (system prompt, security, databases). Replaces
    /// the project's selection and turns the treemap off: the library
    /// detail replaces the content pane, so the treemap would otherwise
    /// still be on when the user comes back to a terminal.
    ///
    /// A docs page (Features, Knowledge, Issues, Project tree) is not a selection: it opens on
    /// the left, where an open file goes, and the selected terminal stays on the right.
    func selectLibraryItem(_ item: LibrarySelection?) {
        if let page = item.flatMap(Self.docsPage) {
            updateNavigation { nav in
                nav.docsPage = page
                if nav.collapsedPane == .files { nav.collapsedPane = nil }
            }
            return
        }
        if item != nil, treemapVisible { treemapVisible = false }
        updateNavigation { nav in
            switch item {
            case .systemPrompt: nav.selection = .systemPrompt
            case .security: nav.selection = .security
            case .databases: nav.selection = .databases
            case .features, .knowledge, .issues, .projectTree: break
            case nil:
                switch nav.selection {
                case .systemPrompt, .security, .databases: nav.selection = nil
                case .session, .runConfig, nil: break
                }
            }
        }
    }

    private static func docsPage(_ item: LibrarySelection) -> DocsPage? {
        switch item {
        case .features: return .features
        case .knowledge: return .knowledge
        case .issues: return .issues
        case .projectTree: return .projectTree
        case .systemPrompt, .security, .databases: return nil
        }
    }

    // Passwords-screen state lives on `PasswordsSelectionState` +
    // `PasswordsSearchState` (see `Views/Passwords/PasswordsState.swift`).
    // Keeping them off AppState is what stops every Passwords
    // keystroke from invalidating `ProjectsDetail`; the two-class
    // split inside Passwords is what stops every keystroke from
    // invalidating `PasswordsSidebar`.
}

/// Wrapper that lets the entry-edit sheet bind to a `PasswordEntry` plus
/// an `isNew` flag through SwiftUI's `.sheet(item:)`. Identifiable so
/// SwiftUI tears the sheet down and rebuilds when the target swaps.
struct EntryEditTarget: Identifiable {
    let id: String
    let entry: PasswordEntry
    let isNew: Bool
}

/// Drives the run-config new/edit sheet via `.sheet(item:)`. `.new`
/// opens the create flow rooted at the project; `.edit` loads the named
/// config for editing. Identifiable so SwiftUI tears the sheet down
/// and rebuilds when the target swaps.
enum RunConfigEditTarget: Identifiable, Hashable {
    case new(projectPath: String)
    case edit(projectPath: String, configName: String)

    var id: String {
        switch self {
        case .new(let path):
            return "new:\(path)"
        case .edit(let path, let name):
            return "edit:\(path):\(name)"
        }
    }

    var projectPath: String {
        switch self {
        case .new(let path): return path
        case .edit(let path, _): return path
        }
    }
}

/// What the Library zone of the Projects sidebar can have selected.
/// Mutually exclusive with terminal selection — see
/// `AppState.selectLibraryItem(_:)`.
enum LibrarySelection: Hashable {
    case systemPrompt(projectPath: String)
    /// Project ▸ Library ▸ Security (CVE Watch).
    case security(projectPath: String)
    /// Project ▸ Library ▸ Databases (Postgres explorer, Lab only for now).
    case databases(projectPath: String)
    /// Project ▸ Library ▸ Features / Knowledge / Issues (the project docs).
    case features(projectPath: String)
    case knowledge(projectPath: String)
    case issues(projectPath: String)
    /// Project ▸ Library ▸ Project tree (the project's pages by entry point).
    case projectTree(projectPath: String)
    // Note: `.subagent`, `.slashCommand`, and `.handoff` cases were
    // removed when their sidebar sections were retired in favour of
    // browsing the underlying files directly via the file-tree sidebar:
    //   `.claude/agents/<name>.md`              (subagents)
    //   `.claude/skills/<name>/SKILL.md`        (skills / slash commands)
    //   `.orchestrator/handoffs/<file>.md`      (handoffs)
    // `SubagentStore` is the only one of the three underlying stores
    // that still exists — it's load-bearing for `send_agent_message`'s
    // template rendering, independent of any sidebar surface.
}
