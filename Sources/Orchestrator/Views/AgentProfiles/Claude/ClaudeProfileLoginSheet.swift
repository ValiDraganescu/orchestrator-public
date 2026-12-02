import AppKit
import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Runs `claude auth login` for one profile in an embedded terminal
/// (`LoginCommandTerminal` — a real PTY so the CLI does its browser flow).
struct ClaudeProfileLoginSheet: View {
    let profile: ClaudeProfile
    @ObservedObject var profiles: ClaudeProfileStore
    @Environment(\.dismiss) private var dismiss

    @State private var exited = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Log in — \(profile.name)")
                .scaledFont(.headline)
            Text("Sign in with the account this profile should use. The browser opens; come back here when it says you're done.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
            LoginCommandTerminal(command: "claude auth login --claudeai",
                                 environment: ClaudeProfileStore.environment(for: profile),
                                 directory: profile.configDir) { exited = true }
                .frame(minWidth: 620, minHeight: 300)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(statusLine)
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Spacer()
                Button(exited ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(exited ? .defaultAction : .cancelAction)
            }
        }
        .padding(16)
        .onChange(of: exited) { _, done in
            if done { Task { await profiles.refreshStatus(profile.id) } }
        }
        .onDisappear { Task { await profiles.refreshStatus(profile.id) } }
    }

    private var statusLine: String {
        guard exited else { return "Waiting for login…" }
        return profiles.statuses[profile.id]?.summary ?? "Checking…"
    }
}
