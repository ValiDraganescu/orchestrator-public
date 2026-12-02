import SwiftUI

/// Root TabView. When unpaired we hide the tab bar and show the pairing
/// flow full-screen — nothing works until the phone is paired with a Mac.
/// After pairing, the app opens on the Weather tab.
struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var tab: AppTab = .weather

    enum AppTab { case weather, vault, reminders }

    var body: some View {
        #if DEBUG
        // `-WeatherOnly` (Simulator): the Weather tab without pairing.
        if ProcessInfo.processInfo.arguments.contains("-WeatherWidgetGallery") {
            WidgetGallery()
        } else if let lock = UserDefaults.standard.string(forKey: "WeatherLockPreview") {
            // `-WeatherLockPreview wind|none`: the weather wallpaper + Live Activity.
            LockScreenPreview(hazard: SevereHazard(rawValue: lock))
        } else if ProcessInfo.processInfo.arguments.contains("-WeatherOnly") {
            WeatherRootView()
        } else {
            tabs
        }
        #else
        tabs
        #endif
    }

    @ViewBuilder
    private var tabs: some View {
        if appState.isPaired {
            TabView(selection: $tab) {
                WeatherRootView()
                    .tabItem { Label("Weather", systemImage: "cloud.sun") }
                    .tag(AppTab.weather)

                VaultRootView()
                    .tabItem { Label("Vault", systemImage: "lock.shield") }
                    .tag(AppTab.vault)

                AlarmsView(sync: appState.alarmSync, linkStatus: appState.link.statusModel)
                    .tabItem { Label("Reminders", systemImage: "alarm") }
                    .tag(AppTab.reminders)
            }
        } else {
            PairingView()
        }
    }
}
