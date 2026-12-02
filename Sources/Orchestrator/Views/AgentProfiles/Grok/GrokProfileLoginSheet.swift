import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Runs `grok login` with the profile's `GROK_HOME` in an embedded
/// terminal (a real PTY, so Grok opens the browser and catches the OAuth
/// callback itself). `profile == nil` logs in the default `~/.grok`.
struct GrokProfileLoginSheet: View {
    let profile: GrokProfile?
    @ObservedObject var profiles: GrokProfileStore
    @Environment(\.dismiss) private var dismiss

    @State private var exited = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Log in to Grok — \(profile?.name ?? "Default")")
                .scaledFont(.headline)
            Text("Sign in with the account this profile should use. The browser opens; come back here when it says you're done.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
            LoginCommandTerminal(command: "grok login",
                                 environment: GrokProfileStore.environment(grokHome: profile?.home),
                                 directory: profile?.home ?? GrokHome.master) { exited = true }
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
        .onChange(of: exited) { _, done in if done { profiles.refreshStatuses() } }
        .onDisappear { profiles.refreshStatuses() }
    }

    private var statusLine: String {
        guard exited else { return "Waiting for login…" }
        return profiles.status(grokHome: profile?.home).summary
    }
}

/// Identifies a login sheet target; `profile == nil` is the default `~/.grok`.
struct GrokLoginTarget: Identifiable {
    let id = UUID()
    let profile: GrokProfile?
}
