import AppKit
import OrchestratorCore
import SwiftUI

/// "Claude Profile ▸" — assigns the account a project's Claudes run under.
/// Used in the project row's context menu and the Assistant header.
struct ClaudeProfileMenu: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var profiles = ClaudeProfileStore.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Menu("Claude Profile") {
            item(nil, title: "Default (~/.claude)")
            if !profiles.profiles.isEmpty { Divider() }
            ForEach(profiles.profiles) { profile in
                item(profile.id, title: profile.name)
            }
            Divider()
            Button("Manage Profiles\u{2026}") {
                UserDefaults.standard.set(SettingsTab.claudeProfiles.rawValue, forKey: SettingsTab.storageKey)
                openSettings()
                NSApp.activate()
            }
        }
    }

    @ViewBuilder
    private func item(_ id: UUID?, title: String) -> some View {
        Button {
            assign(id)
        } label: {
            if root.claudeProfileID == id {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func assign(_ id: UUID?) {
        guard root.claudeProfileID != id else { return }
        // Paused / resumable Claudes keep a transcript id that lives in the
        // CURRENT profile's dir; under the new account they start fresh.
        // Say so before switching rather than surprising the user later.
        if hasClaudeSessions(root.children) {
            let target = profiles.profile(id)?.name ?? "Default (~/.claude)"
            let alert = NSAlert()
            alert.messageText = "Switch \(root.displayTitle) to \u{201C}\(target)\u{201D}?"
            alert.informativeText = "Running Claudes keep their current account. Claudes launched or resumed from now on use \(target); paused conversations start fresh there, because their history and this project's memory belong to the other account."
            alert.addButton(withTitle: "Switch")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.setClaudeProfile(id, for: root)
        if let id { Task { await profiles.refreshStatus(id) } }
    }

    private func hasClaudeSessions(_ list: [TerminalSession]) -> Bool {
        list.contains { ($0.kind == .claude && !$0.isExternal) || hasClaudeSessions($0.children) }
    }
}

/// Small capsule naming a project's non-default profile; orange when that
/// profile is not logged in (its Claudes would stop at a login prompt).
struct ClaudeProfileBadge: View {
    @ObservedObject var root: RootProject
    @ObservedObject private var profiles = ClaudeProfileStore.shared

    var body: some View {
        if let profile = profiles.profile(root.claudeProfileID) {
            let loggedOut = profiles.statuses[profile.id]?.state == .loggedOut
            Text(profile.name)
                .scaledFont(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill((loggedOut ? Color.orange : Color.accentColor).opacity(0.18)))
                .foregroundStyle(loggedOut ? Color.orange : Color.secondary)
                .help(loggedOut
                      ? "Claude profile \u{201C}\(profile.name)\u{201D} is not logged in — Settings → Claude Profiles"
                      : "Claudes in this project run on the \u{201C}\(profile.name)\u{201D} profile (\(profiles.statuses[profile.id]?.summary ?? profile.configDir))")
        }
    }
}
