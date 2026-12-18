import OrchestratorShared
import OrchestratorTailnet
import OrchestratorUI
import SwiftUI

/// Settings → iPhone → Away from home: turn the embedded Tailscale node on
/// or off (`PhoneLinkRemote`), sign in, see the Mac's tailnet address, sign out.
struct PhoneLinkRemoteSection: View {
    @ObservedObject private var remote = PhoneLinkRemote.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmSignOut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Away from home").scaledFont(.subheadline.weight(.semibold))
            Text("Reach this Mac from your iPhone on any network, over your own tailnet. Orchestrator runs Tailscale inside the app on both devices, so you don't need the Tailscale app or a VPN, only a Tailscale account with both devices signed in to it. The link keeps its own encryption from the pairing; Tailscale only carries it.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Reach this Mac over Tailscale", isOn: Binding(get: { remote.enabled },
                                                                    set: { remote.setEnabled($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
            if remote.enabled { statusRow }
            ForEach(remote.health, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if AppFlavor.isLab {
                Text("In Orchestrator Lab the phone link doesn't listen, so no phone can use this route here.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .confirmationDialog("Sign this Mac out of Tailscale?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { remote.signOut() }
        } message: {
            Text("Away from home turns off and this Mac's Tailscale login is deleted. Turning it on again signs in anew and gives the Mac a new address; remove the old one from your Tailscale admin console if you like.")
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch remote.state {
        case .off:
            EmptyView()
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Connecting to Tailscale…").scaledFont(.callout)
            }
        case .needsLogin(let url):
            HStack(spacing: 10) {
                Text(url == nil ? "Waiting for Tailscale's sign-in link…" : "Sign in to put this Mac on your tailnet.")
                    .scaledFont(.callout)
                Button("Sign In…") { if let url { openURL(url) } }
                    .controlSize(.small)
                    .disabled(url == nil)
            }
        case .running(let ip, let tailnet, let dnsName):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text(runningText(ip: ip, tailnet: tailnet, dnsName: dnsName)).scaledFont(.callout)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Sign Out…") { confirmSignOut = true }.controlSize(.small)
                }
                Text("A paired iPhone learns this address the next time it connects, then reaches the Mac from anywhere once Away from home is on in its Away from Home tab.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let message):
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(message).scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { remote.retry() }.controlSize(.small)
            }
        }
    }

    private func runningText(ip: String, tailnet: String?, dnsName: String?) -> String {
        var text = "On your tailnet as \(ip)"
        if let dnsName { text += " (\(dnsName))" }
        if let tailnet { text += " · \(tailnet)" }
        return text
    }
}
