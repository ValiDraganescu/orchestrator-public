import AppKit
import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Settings → Claude Profiles: create profiles, log each into its own
/// account, see which projects use it. A project picks its profile from the
/// project row's context menu (`ClaudeProfileMenu`).
struct ClaudeProfilesSettings: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var profiles = ClaudeProfileStore.shared

    @State private var newName = ""
    @State private var loginTarget: ClaudeProfile?
    @State private var createError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Each profile is a separate Claude Code login with its own memory, transcripts and settings, kept in ~/.claude-profiles/<name>. Projects with no profile use your normal ~/.claude — the same one your terminals outside Orchestrator use.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            List {
                defaultRow
                ForEach(profiles.profiles) { profile in
                    ProfileRow(profile: profile,
                               status: profiles.statuses[profile.id],
                               usedBy: store.projects(usingClaudeProfile: profile.id).map(\.displayTitle),
                               onLogin: { loginTarget = profile },
                               onLogout: { Task { await profiles.logout(profile.id) } },
                               onRename: { profiles.rename(profile.id, to: $0) },
                               onDelete: { confirmDelete(profile) })
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            HStack {
                TextField("New profile name (e.g. Work)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                Button("Create & Log In", action: create)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let createError {
                Text(createError).scaledFont(.caption).foregroundStyle(.red)
            }
        }
        .padding(20)
        .onAppear { profiles.refreshStatuses() }
        .sheet(item: $loginTarget) { profile in
            ClaudeProfileLoginSheet(profile: profile, profiles: profiles)
        }
    }

    private var defaultRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Default").scaledFont(.system(size: 13, weight: .medium))
            Text("~/.claude — unassigned projects and terminals outside Orchestrator")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .padding(.vertical, 3)
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            let profile = try profiles.create(name: name)
            newName = ""
            createError = nil
            loginTarget = profile
        } catch {
            createError = "Could not create the profile: \(error.localizedDescription)"
        }
    }

    private func confirmDelete(_ profile: ClaudeProfile) {
        let users = store.projects(usingClaudeProfile: profile.id).map(\.displayTitle)
        let alert = NSAlert()
        alert.messageText = "Delete profile \u{201C}\(profile.name)\u{201D}?"
        var info = "It is logged out and \(profile.configDir) — this account's memory and transcripts — goes to the Trash."
        if !users.isEmpty {
            info += "\n\nThese projects go back to the default ~/.claude: \(users.joined(separator: ", "))."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.clearClaudeProfile(profile.id)
        Task { await profiles.delete(profile.id) }
    }
}

private struct ProfileRow: View {
    let profile: ClaudeProfile
    let status: ClaudeProfileStatus?
    let usedBy: [String]
    let onLogin: () -> Void
    let onLogout: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var isRenaming = false
    @State private var draft = ""

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            onRename(draft)
                            isRenaming = false
                        }
                        .onExitCommand { isRenaming = false }
                } else {
                    Text(profile.name).scaledFont(.system(size: 13, weight: .medium))
                }
                Text(status?.summary ?? "Checking…")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text("~/.claude-profiles/\(profile.slug)")
                    .scaledFont(.caption.monospaced())
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                if !usedBy.isEmpty {
                    Text("Used by: \(usedBy.joined(separator: ", "))")
                        .scaledFont(.caption)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Spacer()
            if status?.state == .loggedIn {
                Button("Log Out", action: onLogout)
            } else {
                Button("Log In\u{2026}", action: onLogin)
            }
            Menu {
                Button("Rename\u{2026}") {
                    draft = profile.name
                    isRenaming = true
                }
                Button("Log In Again\u{2026}", action: onLogin)
                Divider()
                Button("Copy Shell Alias") { copy(profile.shellAlias) }
                Button("Copy Path") { copy(profile.configDir) }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: profile.configDir)])
                }
                Divider()
                Button("Delete\u{2026}", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 3)
    }

    private var dotColor: Color {
        switch status?.state {
        case .loggedIn: return .green
        case .loggedOut: return .orange
        case .failed: return .red
        default: return .secondary.opacity(0.4)
        }
    }

    private func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
}
