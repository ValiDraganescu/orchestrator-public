import AppKit
import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Settings → Grok Profiles: separate Grok Build logins (`GROK_HOME`
/// dirs), the Grok twin of Claude Profiles. A project follows its Claude
/// profile by name unless pinned from the project menu (`GrokProfileMenu`).
struct GrokProfilesSettings: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject private var profiles = GrokProfileStore.shared

    @State private var newName = ""
    @State private var loginTarget: GrokLoginTarget?
    @State private var createError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Each profile is a separate Grok Build login with its own sessions, memory and config, kept in ~/.grok-profiles/<name>. A project uses the Grok profile named like its Claude profile (create one with the same name to pair them), else your normal ~/.grok. Claude-compatible settings in ~/.claude (hooks, skills) apply to every profile.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            List {
                GrokProfileRow(title: "Default", path: "~/.grok", status: profiles.masterStatus,
                               usedBy: users(of: nil), onLogin: { loginTarget = GrokLoginTarget(profile: nil) },
                               onLogout: { Task { await profiles.logout(nil) } })
                ForEach(profiles.profiles) { profile in
                    GrokProfileRow(title: profile.name, path: "~/.grok-profiles/\(profile.slug)",
                                   status: profiles.statuses[profile.id] ?? .loggedOut,
                                   usedBy: users(of: profile.id),
                                   onLogin: { loginTarget = GrokLoginTarget(profile: profile) },
                                   onLogout: { Task { await profiles.logout(profile.id) } },
                                   onRename: { profiles.rename(profile.id, to: $0) },
                                   onDelete: { confirmDelete(profile) },
                                   shellAlias: profile.shellAlias, home: profile.home)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            HStack {
                TextField("New profile name (e.g. the Claude profile's name)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                Button("Create & Log In", action: create)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let createError {
                Text(createError).scaledFont(.caption).foregroundStyle(.red)
            }
            if AgentEngine.grok.resolveBinary() == nil {
                Label("Grok Build is not installed — Grok agents can't start until `grok` is on this Mac.",
                      systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .onAppear { profiles.refreshStatuses() }
        .sheet(item: $loginTarget) { target in
            GrokProfileLoginSheet(profile: target.profile, profiles: profiles)
        }
    }

    /// Projects whose Grok agents land on `profileID` (nil = `~/.grok`).
    private func users(of profileID: UUID?) -> [String] {
        (store.roots + store.appHomeRoots).filter { root in
            profiles.resolvedProfile(choice: root.grokProfile, claudeProfileID: root.claudeProfileID)?.id == profileID
        }.map(\.displayTitle)
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            let profile = try profiles.create(name: name)
            newName = ""
            createError = nil
            loginTarget = GrokLoginTarget(profile: profile)
        } catch {
            createError = "Could not create the profile: \(error.localizedDescription)"
        }
    }

    private func confirmDelete(_ profile: GrokProfile) {
        let alert = NSAlert()
        alert.messageText = "Delete Grok profile \u{201C}\(profile.name)\u{201D}?"
        alert.informativeText = "It is logged out and \(profile.home) — this account's sessions and memory — goes to the Trash. Projects pinned to it go back to following their Claude profile."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.clearGrokProfile(profile.id)
        Task { await profiles.delete(profile.id) }
    }
}

private struct GrokProfileRow: View {
    let title: String
    let path: String
    let status: GrokAuthStatus
    let usedBy: [String]
    let onLogin: () -> Void
    let onLogout: () -> Void
    var onRename: ((String) -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var shellAlias: String? = nil
    var home: String? = nil

    @State private var isRenaming = false
    @State private var draft = ""

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(status.loggedIn ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            onRename?(draft)
                            isRenaming = false
                        }
                        .onExitCommand { isRenaming = false }
                } else {
                    Text(title).scaledFont(.system(size: 13, weight: .medium))
                }
                Text(status.summary).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                Text(path).scaledFont(.caption.monospaced()).foregroundStyle(AppShellTokens.tertiaryInk)
                if !usedBy.isEmpty {
                    Text("Used by: \(usedBy.joined(separator: ", "))")
                        .scaledFont(.caption)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Spacer()
            if status.loggedIn {
                Button("Log Out", action: onLogout)
            } else {
                Button("Log In\u{2026}", action: onLogin)
            }
            if onRename != nil || onDelete != nil {
                Menu {
                    if onRename != nil {
                        Button("Rename\u{2026}") {
                            draft = title
                            isRenaming = true
                        }
                    }
                    Button("Log In Again\u{2026}", action: onLogin)
                    Divider()
                    if let shellAlias { Button("Copy Shell Alias") { copy(shellAlias) } }
                    if let home {
                        Button("Copy Path") { copy(home) }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: home)])
                        }
                    }
                    if let onDelete {
                        Divider()
                        Button("Delete\u{2026}", role: .destructive, action: onDelete)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.vertical, 3)
    }

    private func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
}
