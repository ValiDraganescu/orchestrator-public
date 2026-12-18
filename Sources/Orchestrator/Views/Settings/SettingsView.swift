import OrchestratorCore
import SwiftUI

/// Settings window. Deep link: other surfaces write the raw value (e.g.
/// `"claude_profiles"`) to `UserDefaults` under `SettingsTab.storageKey`,
/// then call `openSettings()` to land on that tab.
enum SettingsTab: String, Hashable {
    case features
    case launcher
    case narration
    case notifications
    case claudeProfiles = "claude_profiles"
    case grokProfiles = "grok_profiles"
    case localModels = "local_models"
    case pullRequests = "pull_requests"
    case iphone
    case browserExtension = "browser_extension"
    case security
    case video
    case doctor

    static let storageKey = "settingsTab"
}

struct SettingsView: View {
    @AppStorage(SettingsTab.storageKey) private var selectedTab: SettingsTab = .narration

    var body: some View {
        TabView(selection: $selectedTab) {
            FeaturesSettings()
                .tabItem { Label("Features", systemImage: "switch.2") }
                .tag(SettingsTab.features)
            LauncherSettings()
                .tabItem { Label("Launcher", systemImage: "command") }
                .tag(SettingsTab.launcher)
            NarrationSettings()
                .tabItem { Label("Narration", systemImage: "speaker.wave.2") }
                .tag(SettingsTab.narration)
            NotificationSettings()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
                .tag(SettingsTab.notifications)
            ClaudeProfilesSettings()
                .tabItem { Label("Claude Profiles", systemImage: "person.2") }
                .tag(SettingsTab.claudeProfiles)
            GrokProfilesSettings()
                .tabItem { Label("Grok Profiles", systemImage: "person.2.circle") }
                .tag(SettingsTab.grokProfiles)
            LocalModelsSettings()
                .tabItem { Label("Local Models", systemImage: "cpu") }
                .tag(SettingsTab.localModels)
            PullRequestSettings()
                .tabItem { Label("Pull Requests", systemImage: "arrow.triangle.pull") }
                .tag(SettingsTab.pullRequests)
            PhoneLinkSettings()
                .tabItem { Label("iPhone", systemImage: "iphone") }
                .tag(SettingsTab.iphone)
            BrowserExtensionSettings()
                .tabItem { Label("Extension", systemImage: "puzzlepiece.extension") }
                .tag(SettingsTab.browserExtension)
            SecuritySettingsPane()
                .tabItem { Label("Security", systemImage: "shield") }
                .tag(SettingsTab.security)
            if AppFeature.video.isAvailable {
                VideoSettings()
                    .tabItem { Label("Video", systemImage: "film") }
                    .tag(SettingsTab.video)
            }
            DoctorSettings()
                .tabItem { Label("Doctor", systemImage: "stethoscope") }
                .tag(SettingsTab.doctor)
        }
        .frame(width: 640, height: 580)
    }
}
