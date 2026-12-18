import SwiftUI

/// The Away from Home tab: the phone's embedded Tailscale node
/// (`TailnetAccess`), which lets the link reach the Mac on any network.
/// Shows how the link reaches the Mac now, the switch, the sign-in, and
/// whether the Mac has offered its tailnet address yet.
struct TailnetView: View {
    @ObservedObject var access: TailnetAccess
    @ObservedObject var linkStatus: LinkStatusModel
    @Environment(\.openURL) private var openURL
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LinkStatusRow(status: linkStatus.status, security: linkStatus.security,
                                  overTailnet: linkStatus.overTailnet)
                    if !linkStatus.remoteOffered {
                        Label("Turn on Away from home on the Mac too (Settings → iPhone), then open this app once on the Mac's Wi-Fi so it learns where to find the Mac.",
                              systemImage: "desktopcomputer")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: { Text("Mac") }

                Section {
                    Toggle("Reach the Mac over Tailscale", isOn: Binding(get: { access.enabled },
                                                                        set: { access.setEnabled($0) }))
                    if access.enabled { statusRow }
                } header: { Text("This iPhone") } footer: {
                    Text("Syncs with your Mac on any network, over your own tailnet. Tailscale runs inside this app, so you don't need the Tailscale app or a VPN: sign in with the same Tailscale account as the Mac. It works while the app is open and when iOS lets it refresh in the background. The link keeps its own encryption from the pairing; Tailscale only carries it.")
                }
            }
            .navigationTitle("Away from Home")
            .refreshable { await AppState.current?.link.reconnectNow() }
            .confirmationDialog("Sign this iPhone out of Tailscale?", isPresented: $confirmSignOut,
                                titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { access.signOut() }
            } message: {
                Text("Away from home turns off and this iPhone's Tailscale login is deleted.")
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch access.state {
        case .off:
            EmptyView()
        case .starting:
            HStack { ProgressView(); Text("Connecting to Tailscale…") }
        case .needsLogin(let url):
            if let url {
                Button { openURL(url) } label: {
                    Label("Sign In to Tailscale", systemImage: "person.crop.circle.badge.checkmark")
                }
            } else {
                HStack { ProgressView(); Text("Waiting for Tailscale's sign-in link…") }
            }
        case .running(let ip, let tailnet):
            VStack(alignment: .leading, spacing: 4) {
                Label("On your tailnet as \(ip)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if let tailnet {
                    Text(tailnet).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("Sign Out of Tailscale…", role: .destructive) { confirmSignOut = true }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Button("Try Again") { access.retry() }
        }
    }
}
