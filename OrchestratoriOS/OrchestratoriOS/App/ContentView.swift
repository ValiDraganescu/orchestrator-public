import SwiftUI

/// Root TabView. When unpaired we hide the tab bar and show the pairing
/// flow full-screen — nothing works until the phone is paired with a Mac.
/// After pairing, the app opens on the Weather tab.
struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var tab: AppTab = Self.initialTab

    enum AppTab { case weather, vault, reminders, away }

    /// The Weather tab, or in a debug build `-InitialTab away`.
    private static var initialTab: AppTab {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "InitialTab") == "away" { return .away }
        #endif
        return .weather
    }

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
        } else if ProcessInfo.processInfo.arguments.contains("-TabsUnpaired") {
            // `-TabsUnpaired` (Simulator, which can't pair): the tab bar as a
            // paired phone sees it, with the link offline. `-InitialTab away`
            // opens on that tab.
            tabView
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
            tabView
        } else {
            PairingView()
        }
    }

    private var tabView: some View {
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

            TailnetView(access: appState.tailnet, linkStatus: appState.link.statusModel)
                .tabItem { Label("Away from Home", systemImage: "globe") }
                .tag(AppTab.away)
        }
    }
}
