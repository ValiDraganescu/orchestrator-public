import SwiftUI
import OrchestratorUI

/// Root content view. Wraps both DesignLab tabs in `AppShellLayout` —
/// the whole point of this app is to dogfood the shared shell, so we
/// route every screen through it. Tabs live in the top bar (replacing
/// the title) instead of a bottom bar.
struct DesignLabContentView: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        // Render only the active tab — stacking both `AppShellLayout`s
        // in a ZStack made macOS merge two NavigationSplitView toolbars
        // and the auto-injected sidebar-toggle jumped sides depending
        // on which layer was last active. DesignLab tabs don't carry
        // state worth preserving across switches, so a plain switch
        // wins.
        switch state.tab {
        case .singleSidebar:
            // One sidebar: project + worktree pickers replace the
            // projects column.
            AppShellLayout(
                sidebarWidth: AppShellSidebarWidth(min: 280, ideal: 330, max: 420),
                infoMinHeight: 80,
                infoIdealHeight: 180
            ) {
                tabsBar
            } sidebar: {
                SingleSidebar(model: state.singleSidebar)
            } content: {
                SingleSidebarContent(model: state.singleSidebar)
            } info: {
                SingleSidebarChannelPane()
            } windowToolbar: {
                projectsToolbar
            }
        case .agents:
            // Claude + Grok agents side by side: engine marking variants,
            // spawn flow, and the per-engine launch wiring.
            AppShellLayout(
                sidebarWidth: AppShellSidebarWidth(min: 280, ideal: 320, max: 420),
                infoMinHeight: 80,
                infoIdealHeight: 120
            ) {
                tabsBar
            } sidebar: {
                MixedTeamSidebar(model: state.mixedAgents)
            } content: {
                MixedAgentDetail(model: state.mixedAgents)
            } info: {
                MixedAgentsChannelPane(model: state.mixedAgents)
            } windowToolbar: {
                projectsToolbar
            }
        case .projects:
            AppShellLayout(
                sidebarWidth: AppShellSidebarWidth(min: 220, ideal: 260, max: 380)
            ) {
                tabsBar
            } sidebar: {
                ProjectsSidebar()
            } content: {
                ProjectsDetail()
            } windowToolbar: {
                projectsToolbar
            }
        case .passwords:
            AppShellLayout(
                sidebarWidth: AppShellSidebarWidth(min: 200, ideal: 240, max: 320)
            ) {
                tabsBar
            } sidebar: {
                PasswordsSidebar()
            } content: {
                PasswordsDetail()
            } windowToolbar: {
                passwordsToolbar
            }
        case .sandbox:
            AppShellLayout(
                infoMinHeight: 80,
                infoIdealHeight: 140
            ) {
                tabsBar
            } sidebar: {
                SandboxSidebar()
            } content: {
                SandboxDetail()
            } info: {
                SandboxInfoPane()
            } windowToolbar: {
                sandboxToolbar
            }
        }
    }

    /// Trailing-edge spacer that pushes `.primaryAction` items flush
    /// against the right edge under `.windowStyle(.hiddenTitleBar)`.
    /// Reused by every per-tab toolbar.
    @ToolbarContentBuilder
    private var trailingSpacer: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Spacer().frame(maxWidth: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var projectsToolbar: some ToolbarContent {
        trailingSpacer
        ToolbarItem(placement: .primaryAction) {
            RunConfigToolbar(
                items: DesignLabContentView.demoRunConfigs,
                selection: Binding(
                    get: { state.runConfigSelection },
                    set: { state.runConfigSelection = $0 }
                ),
                staticEntries: [
                    RunConfigStaticEntry(label: "Edit Configurations\u{2026}") {
                        state.runConfigLastAction = "Edit Configurations…"
                    }
                ],
                onRun: { state.runConfigLastAction = "run(\($0))" },
                onDebug: { state.runConfigLastAction = "debug(\($0))" },
                onOverflow: { state.runConfigLastAction = "overflow(\($0))" }
            )
        }
        ToolbarItem(placement: .primaryAction) {
            actionsMenu
        }
    }

    private var actionsMenu: some View {
        Menu {
            Button("New Component\u{2026}") { }
            Button("Export Snapshot") { }
            Divider()
            Menu("Theme") {
                Button("Light") { }
                Button("Dark") { }
                Button("System") { }
            }
            Divider()
            Button("Open Documentation") { }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Actions")
    }

    // MARK: Passwords toolbar

    @ToolbarContentBuilder
    private var passwordsToolbar: some ToolbarContent {
        trailingSpacer
        ToolbarItem(placement: .primaryAction) {
            VaultLockPill()
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("New Entry\u{2026}") { }
                Button("New Tag\u{2026}") { }
                Divider()
                Button("Import CSV\u{2026}") { }
                Button("Export Vault\u{2026}") { }
                Divider()
                Button("Lock Vault Now") { }
            } label: {
                Label("Vault", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Vault actions")
        }
    }

    // MARK: Sandbox toolbar

    @ToolbarContentBuilder
    private var sandboxToolbar: some ToolbarContent {
        trailingSpacer
        ToolbarItem(placement: .primaryAction) {
            actionsMenu
        }
    }

    static let demoRunConfigs: [RunConfigToolbarItem<String>] = [
        RunConfigToolbarItem(
            id: "dev",
            name: "dev",
            icon: .badge(letter: "n", color: Color(red: 0.65, green: 0.20, blue: 0.20)),
            dirty: true
        ),
        RunConfigToolbarItem(
            id: "build",
            name: "build",
            icon: .badge(letter: "n", color: Color(red: 0.20, green: 0.45, blue: 0.70))
        ),
        RunConfigToolbarItem(
            id: "test",
            name: "test",
            icon: .symbol("checkmark.seal.fill")
        ),
        RunConfigToolbarItem(
            id: "current-file",
            name: "Current File",
            icon: .symbol("doc.text"),
            dirty: true
        )
    ]

    private var tabsBar: some View {
        AppShellTabsBar(
            items: DesignTab.allCases.map(\.shellItem),
            selection: Binding(
                get: { state.tab },
                set: { state.tab = $0 }
            ),
            style: .topBar
        )
    }
}
