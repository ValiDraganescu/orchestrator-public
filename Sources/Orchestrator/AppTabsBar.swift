import SwiftUI
import OrchestratorCore
import OrchestratorSecurity
import OrchestratorUI

/// Bottom tab strip bound to `AppState.currentTab`. Thin adapter over
/// the shared `AppShellTabsBar` so the call sites in `ContentView` stay
/// declarative. (Voice status lives in the floating `VoiceHUD` bubble,
/// not here.)
struct AppTabsBar: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var security: SecurityStore
    @ObservedObject private var features = FeatureSettings.shared

    var body: some View {
        // Security carries the open findings across projects (the store's
        // count, not its rows).
        let open = security.totalOpen
        AppShellTabsBar(
            items: state.tabOrder.filter { features.isOn($0.feature) }.map { $0.shellItem(badge: $0 == .security && open > 0 ? "\(open)" : nil) },
            selection: Binding(
                get: { state.currentTab },
                set: { newValue in
                    if newValue != state.currentTab {
                        PerfLog.event("tab → \(newValue.rawValue)")
                    }
                    state.currentTab = newValue
                }
            ),
            onMove: { tab, index in state.moveTab(tab, to: index) },
            onResetOrder: state.isDefaultTabOrder ? nil : { state.resetTabOrder() }
        )
    }
}
