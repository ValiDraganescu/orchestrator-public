import OrchestratorUI
import OrchestratorWeather
import SwiftUI

/// The Weather tab's toolbar item: Refresh (⌘R), present only while the
/// tab is in front, so ⌘R is free on the other tabs.
struct WeatherToolbar: ToolbarContent {
    @ObservedObject var state: AppState
    @ObservedObject var ui: WeatherTabUIState

    var body: some ToolbarContent {
        if state.currentTab == .weather {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await ui.refresh(WeatherWiring.store) }
                } label: {
                    if ui.refreshing {
                        // The native spinner animates in Core Animation.
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh every place's forecast (⌘R)")
                .disabled(ui.refreshing)
            }
        }
    }
}
