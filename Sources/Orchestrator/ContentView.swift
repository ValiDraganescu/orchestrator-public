import SwiftUI
import OrchestratorCore
import OrchestratorSecurity
import OrchestratorUI
import OrchestratorWeather

/// Top-level switcher between the bottom-strip tabs.
///
/// Every screen stays mounted in a ZStack, gated by opacity + hit-testing.
/// `switch`-based tab swapping would tear down the inactive subtree and
/// blow away every local `@State` (expansion flags, focused-run id, etc.).
/// Keep all tabs alive. Screens whose state lives at their root (or in a
/// model) drop their content while hidden with `WhileShown` (Passwords,
/// Servers, Assistant), so a hidden tab costs no layout or body
/// updates; Projects, Notes and Pull Requests keep theirs (drafts
/// and editor state live in their subviews).
///
/// The sidebar tabs — Projects, Notes, Passwords — share ONE
/// `NavigationSplitView` (`sidebarTabs`): each column holds the three
/// tabs' views stacked the same way. The window has a single toolbar, so
/// it can only ever carry one sidebar toggle, bound to one split view;
/// with a split view per tab the toggle stayed bound to Projects', and on
/// Notes / Passwords it collapsed the invisible Projects sidebar instead
/// (all three also shared one `NSSplitView` autosave entry). With one
/// split view the system toggle always acts on the sidebar on screen;
/// each tab keeps its own shown / collapsed state in
/// `AppState.collapsedSidebarTabs`. Never add a second
/// `NavigationSplitView` to this window — see
/// docs/adr/0009-sidebar-tabs-share-one-split-view.md (symptoms, the
/// fixes that don't work, and how to diagnose it).
///
/// This app deliberately skips `AppShellLayout`'s in-app top bar — the macOS
/// window already provides the chrome (traffic lights + sidebar toggle
/// via `.windowStyle(.hiddenTitleBar)`), so a second "Orchestrator V2"
/// title strip below it is just wasted vertical space.
struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var security: SecurityStore

    /// The last sidebar tab that was current — what the shared split view
    /// keeps showing while a sidebar-less tab is up, so leaving for
    /// Pull Requests and back doesn't flip its sidebar.
    @State private var lastSidebarTab: AppTab = .projects
    @ObservedObject private var features = FeatureSettings.shared
    /// The detail column's width: caps the Projects toolbar, which can't
    /// size a scrolling strip by itself.
    @State private var detailWidth: CGFloat = 800
    /// The project picker's width in the toolbar: the starred strip gets
    /// what's left of `detailWidth`.
    @State private var pickerWidth: CGFloat = 0

    /// The split view columns' minimums, answered by `MinimumSizeBoundary`
    /// instead of measuring the columns' content. The window's own minimum
    /// is 900 × 600; the detail gives way down to this (`PaneFit`).
    private static let detailMinWidth: CGFloat = 360
    private static let columnMinHeight: CGFloat = 300

    /// The tab the shared split view shows.
    private var sidebarTab: AppTab {
        state.currentTab.hasSidebar ? state.currentTab : lastSidebarTab
    }

    var body: some View {
        PerfLog.render("ContentView")
        return ZStack {
            sidebarTabs
                .opacity(state.currentTab.hasSidebar ? 1 : 0)
                .allowsHitTesting(state.currentTab.hasSidebar)
                .environment(\.screenIsShown, state.currentTab.hasSidebar)

            // Pull Requests: sidebar-less; one project at a
            // time through its own header picker.
            PullRequestsScreen()
                // The dock floats over the page.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
            .opacity(state.currentTab == .pullRequests ? 1 : 0)
            .allowsHitTesting(state.currentTab == .pullRequests)
            .environment(\.screenIsShown, state.currentTab == .pullRequests)
            .background(PerfRenderProbe(label: "AppShellLayout.pullRequests"))

            // Servers has no sidebar — a single full-width pane over the
            // shared bottom tab strip. It self-gates its port polling on
            // `state.currentTab` since the ZStack keeps it mounted.
            WebServersScreen()
                // The dock floats over the page.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
            .opacity(state.currentTab == .servers ? 1 : 0)
            .allowsHitTesting(state.currentTab == .servers)
            .environment(\.screenIsShown, state.currentTab == .servers)
            .background(PerfRenderProbe(label: "AppShellLayout.servers"))

            // Assistant is sidebar-less like Servers — one persistent
            // Claude terminal + voice bar over the shared tab strip. It
            // self-gates session creation/resume on `state.currentTab`
            // since the ZStack keeps it mounted.
            AssistantScreen()
                // The dock floats over the page.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
            .opacity(state.currentTab == .assistant ? 1 : 0)
            .allowsHitTesting(state.currentTab == .assistant)
            .environment(\.screenIsShown, state.currentTab == .assistant)
            .background(PerfRenderProbe(label: "AppShellLayout.assistant"))

            // Audio: the app's player over its playlist. Playback lives in
            // `AudioNowPlaying`, so it goes on while another tab shows.
            WhileShown { AudioPlayerScreen() }
                // The dock floats over the page.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
            .opacity(state.currentTab == .audio ? 1 : 0)
            .allowsHitTesting(state.currentTab == .audio)
            .environment(\.screenIsShown, state.currentTab == .audio)
            .background(PerfRenderProbe(label: "AppShellLayout.audio"))

            // Wallpaper: the controls of the live wallpaper. The wallpaper
            // itself is the helper process (`WallpaperController`), so it
            // goes on whatever tab shows.
            WhileShown { WallpaperScreen() }
                // The dock floats over the page.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
            .opacity(state.currentTab == .wallpaper ? 1 : 0)
            .allowsHitTesting(state.currentTab == .wallpaper)
            .environment(\.screenIsShown, state.currentTab == .wallpaper)
            .background(PerfRenderProbe(label: "AppShellLayout.wallpaper"))

            // Video (the Lab only while it is designed): an agent beside the
            // video it edits. The model is `VideoStudio.shared`, so the place
            // in the video survives the tab being hidden.
            if AppFeature.video.isAvailable {
                WhileShown { VideoScreen() }
                    // The dock floats over the page.
                    .safeAreaBar(edge: .bottom) { AppTabsBar() }
                    .opacity(state.currentTab == .video ? 1 : 0)
                    .allowsHitTesting(state.currentTab == .video)
                    .environment(\.screenIsShown, state.currentTab == .video)
                    .background(PerfRenderProbe(label: "AppShellLayout.video"))
            }
        }
        // The sidebar toggle shows only over a tab that has a sidebar.
        .background(SidebarToggleVisibility(hidden: !state.currentTab.hasSidebar).frame(width: 0, height: 0))
        // Persist the tab (state.json via the store's debounced save) so a
        // relaunch reopens where the user left off.
        // A feature switched off while its tab is up: back to Projects.
        .onChange(of: features.disabled) { _, _ in
            if !features.isOn(state.currentTab.feature) { state.currentTab = .projects }
        }
        .onChange(of: state.currentTab) { _, tab in
            if tab.hasSidebar { lastSidebarTab = tab }
            if let mirrored = OrchestratorCore.AppTab(rawValue: tab.rawValue), mirrored != store.currentTab {
                store.currentTab = mirrored
            }
        }
    }

    /// Projects, Notes, Passwords, Security and Weather: one split view whose sidebar
    /// and detail columns each stack the tabs' views. Notes' sidebar
    /// installs the ⇧⌥Space hotkey on appear — it stays mounted.
    private var sidebarTabs: some View {
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: sidebarVisibility) {
                let limits = sidebarTab.sidebarWidth
                // The column is its own hosting view, re-asked for its
                // minimum on every update: answer it without measuring
                // the layers (`MinimumSizeBoundary`).
                MinimumSizeBoundary(minWidth: limits.min, minHeight: Self.columnMinHeight) {
                    ZStack {
                        layer(.projects) { ProjectsSidebar() }
                        layer(.notes) { NotesSidebar() }
                        layer(.passwords) { WhileShown { PasswordsSidebar() } }
                        layer(.security) { WhileShown { SecuritySidebar() } }
                        layer(.weather) { WhileShown { WeatherSidebar(store: WeatherWiring.store, ui: state.weather) } }
                    }
                }
                .background {
                    SidebarResizeHandle(width: sidebarWidth, range: limits.min...limits.max) {
                        state.saveSidebarWidths()
                    }
                    .frame(width: 0, height: 0)
                }
                .navigationSplitViewColumnWidth(sidebarWidth.wrappedValue)
            } detail: {
                // Same as the sidebar: the detail column's hosting view is
                // asked for its minimum on every keystroke's update, and
                // measuring all four layers for it was ~54% of main.
                MinimumSizeBoundary(minWidth: Self.detailMinWidth, minHeight: Self.columnMinHeight) {
                    ZStack {
                        layer(.projects) { ProjectsDetail() }
                            .background(PerfRenderProbe(label: "AppShellLayout.projects"))
                        layer(.notes) { NotesDetail() }
                            .background(PerfRenderProbe(label: "AppShellLayout.notes"))
                        layer(.passwords) { WhileShown { PasswordsDetail() } }
                            .background(PerfRenderProbe(label: "AppShellLayout.passwords"))
                        layer(.security) { WhileShown { SecurityScreen() } }
                            .background(PerfRenderProbe(label: "AppShellLayout.security"))
                        layer(.weather) { WhileShown { WeatherDetail(store: WeatherWiring.store, ui: state.weather) } }
                            .background(PerfRenderProbe(label: "AppShellLayout.weather"))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The dock floats over the detail column only: over the
                // sidebar it would be glass on the sidebar's glass.
                .safeAreaBar(edge: .bottom) { AppTabsBar() }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
                .toolbar {
                    ProjectsToolbar(state: state, store: store, width: detailWidth, pickerWidth: $pickerWidth)
                    SecurityToolbar(state: state, store: security)
                    WeatherToolbar(state: state, ui: state.weather)
                }
            }
        }
        // ⇧⇧ Search Everywhere: the popup over the whole window.
        .overlay { SearchEverywhereHost() }
        // ⌥⌘N New Scratch File: the language popup over the whole window.
        .overlay { NewScratchHost() }
        // CVE Watch's sheets, hoisted here: the Security tab and Project ▸
        // Security both open them (CLAUDE.md "Sheet hoisting").
        .sheet(item: $state.securityIgnoreTarget) { target in
            SecurityIgnoreSheet(target: target, confirm: { reason, days in
                state.securityIgnoreTarget = nil
                Task { await security.ignore(findingID: target.findingID, reason: reason, reviewInDays: days) }
            }, cancel: { state.securityIgnoreTarget = nil })
        }
        .alert(item: $state.securityBudgetPrompt) { prompt in
            Alert(
                title: Text("Field report budget spent"),
                message: Text("Today's field reports cost \(SecurityFormatting.usd(prompt.spentTodayUSD)) of the \(SecurityFormatting.usd(prompt.dailyUSD)) daily budget. Run Grok for \(prompt.cveID) anyway (about \(SecurityFormatting.usd(prompt.estimateUSD)))?"),
                primaryButton: .default(Text("Run anyway")) {
                    SecurityActions.requestReport(cveID: prompt.cveID, force: true, store: security, ui: state.security, state: state)
                },
                secondaryButton: .cancel())
        }
    }

    /// The current sidebar's width: dragged with `SidebarResizeHandle`,
    /// kept per tab.
    private var sidebarWidth: Binding<CGFloat> {
        let key = sidebarTab.rawValue
        let limits = sidebarTab.sidebarWidth
        return Binding(
            get: { min(max(state.sidebarWidths[key] ?? limits.ideal, limits.min), limits.max) },
            set: { state.setSidebarWidth($0, for: key) }
        )
    }

    /// One tab's view inside a shared column: visible and clickable only
    /// while that tab is the split view's tab.
    private func layer<V: View>(_ tab: AppTab, @ViewBuilder _ view: () -> V) -> some View {
        view()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(sidebarTab == tab ? 1 : 0)
            .allowsHitTesting(sidebarTab == tab)
            .environment(\.screenIsShown, Self.layerIsShown(tab, sidebarTab: sidebarTab, currentTab: state.currentTab))
    }

    /// A layer of the shared split view is on screen only while its tab is the one in front:
    /// not while another sidebar tab's layer covers it, and not while a tab without a sidebar
    /// covers the split view (which then still holds the last sidebar tab).
    static func layerIsShown(_ tab: AppTab, sidebarTab: AppTab, currentTab: AppTab) -> Bool {
        sidebarTab == tab && currentTab.hasSidebar
    }

    /// The shared split view's sidebar, read from and written to the
    /// current sidebar tab's entry — so the toolbar toggle collapses the
    /// sidebar on screen, and each tab comes back the way it was left.
    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { state.collapsedSidebarTabs.contains(sidebarTab) ? .detailOnly : .all },
            // Over a tab without a sidebar the toggle has nothing of its own
            // to collapse: it would change the hidden sidebar tab's.
            set: { if state.currentTab.hasSidebar { state.setSidebarCollapsed($0 == .detailOnly, for: sidebarTab) } }
        )
    }
}

private extension AppTab {
    /// Tabs laid out as sidebar + detail; they share `ContentView.sidebarTabs`.
    var hasSidebar: Bool {
        switch self {
        case .projects, .notes, .passwords, .security, .weather: return true
        case .servers, .assistant, .pullRequests, .audio, .wallpaper, .video: return false
        }
    }

    var sidebarWidth: AppShellSidebarWidth {
        switch self {
        case .notes: return AppShellSidebarWidth(min: 240, ideal: 290, max: 700)
        case .passwords: return AppShellSidebarWidth(min: 240, ideal: 300, max: 700)
        case .security: return AppShellSidebarWidth(min: 220, ideal: 270, max: 600)
        case .weather: return AppShellSidebarWidth(min: 220, ideal: 270, max: 420)
        // One sidebar: scope card + workspace (it replaced two columns).
        case .projects: return AppShellSidebarWidth(min: 260, ideal: 320, max: 1000)
        default: return .default
        }
    }
}

/// Invisible helper that fires a `PerfLog.render` each time its body
/// is evaluated. Wrapped behind `.background(...)` so we can observe
/// wrapper-level re-evaluations without editing the shared
/// `AppShellLayout` in `OrchestratorUI`.
private struct PerfRenderProbe: View {
    let label: String
    var body: some View {
        PerfLog.render(label)
        return Color.clear
    }
}

