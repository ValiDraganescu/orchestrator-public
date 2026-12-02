import AppKit
import SwiftUI
import OrchestratorCore

/// One Orchestrator window (File ▸ New Window opens more). The window
/// owns its navigation: which tab, which project, sheet targets, the
/// Passwords selection. Two windows can therefore show different
/// projects side by side. The stores (terminals, vault, pull requests, …) are
/// app-wide and come in through the environment.
///
/// A project's own navigation (selected agent, worktree, Files mode)
/// still lives on `RootProject.navigation`: the same project open in two
/// windows shows the same place in both.
struct OrchestratorWindow: View {
    @EnvironmentObject private var store: TerminalStore
    @StateObject private var appState = AppState()
    @StateObject private var passwordsSelection = PasswordsSelectionState()
    @StateObject private var passwordsSearch = PasswordsSearchState()
    @Environment(\.appearsActive) private var appearsActive
    @ObservedObject private var tour = WelcomeTour.shared

    /// App-wide launch work (load state.json, boot the control plane, …).
    /// Idempotent: every window calls it, only the first does anything.
    let boot: () -> Void

    var body: some View {
        ContentView()
            // The window's ground is the system's behind-window material
            // (`WindowTranslucency`): no SwiftUI ground on top of it.
            .containerBackground(.clear, for: .window)
            .environmentObject(appState)
            .environmentObject(passwordsSelection)
            .environmentObject(passwordsSearch)
            .focusedSceneObject(appState)
            .background(WindowProbe { window in
                WindowStates.shared.attach(window, to: appState)
                if let window { WindowTranslucency.apply(to: window) }
            })
            .onAppear {
                boot()
                // Reopen the project (and, through its navigation record,
                // the agent / worktree / mode) last shown in any window.
                appState.bind(store: store)
                // `TerminalStore.currentTab` is the persisted copy
                // (state.json); `AppState.currentTab` drives this window.
                if let restored = AppTab(rawValue: store.currentTab.rawValue), FeatureSettings.shared.isOn(restored.feature) {
                    appState.currentTab = restored
                }
                WindowStates.shared.register(appState)
                tour.showOnFirstLaunch(in: appState, hasProjects: !store.roots.isEmpty)
                // Files Finder handed over before this window existed.
                ExternalFileOpens.shared.flush()
            }
            // The welcome tour, on the one window that asked for it.
            .sheet(isPresented: Binding(get: { tour.window == ObjectIdentifier(appState) },
                                        set: { if !$0 { tour.close() } })) {
                WelcomeSheet { tour.close() }.appTextScale()
            }
            .onChange(of: appearsActive, initial: true) { _, active in
                if active { WindowStates.shared.becameActive(appState) }
            }
    }
}

/// Hands back the `NSWindow` hosting this view once it is in one.
private struct WindowProbe: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
