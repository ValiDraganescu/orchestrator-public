import AppKit
import OrchestratorCore
import SwiftUI

/// "Grok Profile ▸" — the account a project's Grok agents run under. By
/// default it follows the Claude profile (the Grok profile of the same
/// name, else `~/.grok`); the menu can pin `~/.grok` or a profile instead.
struct GrokProfileMenu: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var profiles = GrokProfileStore.shared
    @ObservedObject private var claudeProfiles = ClaudeProfileStore.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Menu("Grok Profile") {
            item(.followClaude, title: followTitle)
            Divider()
            item(.master, title: "Default (~/.grok)")
            ForEach(profiles.profiles) { profile in
                item(.profile(profile.id), title: profile.name)
            }
            Divider()
            Button("Manage Grok Profiles\u{2026}") {
                UserDefaults.standard.set(SettingsTab.grokProfiles.rawValue, forKey: SettingsTab.storageKey)
                openSettings()
                NSApp.activate()
            }
        }
    }

    /// "Follow Claude Profile (→ Work)" names where following lands now.
    private var followTitle: String {
        let landing = GrokProfileChoice.followClaude.resolve(
            claudeProfile: claudeProfiles.profile(root.claudeProfileID), grokProfiles: profiles.profiles)
        return "Follow Claude Profile (\u{2192} \(landing?.name ?? "Default"))"
    }

    @ViewBuilder
    private func item(_ choice: GrokProfileChoice, title: String) -> some View {
        Button {
            store.setGrokProfile(choice, for: root)
            profiles.refreshStatuses()
        } label: {
            if root.grokProfile == choice {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}
