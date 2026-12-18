import OrchestratorCore
import OrchestratorShared
import SwiftUI
import OrchestratorUI

/// Settings → iPhone: the phone link (`PhoneLinkHub`). Shows whether the Mac
/// is listening, the paired devices (connected now / last synced, Forget),
/// Pair iPhone… (the QR sheet) and Away from home (`PhoneLinkRemoteSection`:
/// the embedded Tailscale node). There is no server of ours: the phone syncs
/// its vault and reminder alarms with this Mac on the same Wi-Fi, or over the
/// user's tailnet when Away from home is on.
struct PhoneLinkSettings: View {
    @ObservedObject private var hub = PhoneLinkHub.shared
    @State private var showPairing = false
    @State private var pendingForget: PairedDevice?

    private var paired: [PairedDevice] { hub.devices.filter(\.isConfirmed) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("iPhone").scaledFont(.title3.weight(.semibold))
                    Text("Your iPhone syncs the password vault and reminder alarms straight with this Mac whenever both are on the same Wi-Fi, or from anywhere with Away from home below. No server of ours sits in between; the link is encrypted with a key from the pairing QR.")
                        .scaledFont(.callout)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                listenerRow
                devicesSection
                Button("Pair iPhone…") { showPairing = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(AppFlavor.isLab)
                Divider()
                PhoneLinkRemoteSection()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showPairing) {
            PhoneLinkPairingSheet()
        }
        .confirmationDialog("Forget \(pendingForget?.name ?? "this device")?",
                            isPresented: Binding(get: { pendingForget != nil }, set: { if !$0 { pendingForget = nil } }),
                            presenting: pendingForget) { device in
            Button("Forget", role: .destructive) { hub.forget(device.id) }
        } message: { _ in
            Text("It stops syncing with this Mac until you pair it again. Its vault and alarms stay on the phone.")
        }
    }

    private var listenerRow: some View {
        HStack(spacing: 8) {
            Circle().fill(listenerColor).frame(width: 8, height: 8)
            Text(listenerText).scaledFont(.callout)
        }
    }

    private var listenerText: String {
        switch hub.listenerState {
        case .listening(let port): return "Listening on this Mac's network (port \(port))"
        case .starting: return "Starting…"
        case .off(let why): return why
        case .failed(let why): return "Not listening: \(why)"
        }
    }

    private var listenerColor: Color {
        switch hub.listenerState {
        case .listening: return .green
        case .starting: return .yellow
        case .off: return .secondary
        case .failed: return .red
        }
    }

    @ViewBuilder
    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paired devices").scaledFont(.subheadline.weight(.semibold))
            if paired.isEmpty {
                Text("None yet. Pair your iPhone to sync the vault and get reminders as alarms on it.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            } else {
                ForEach(paired) { device in
                    PhoneLinkDeviceRow(device: device, connected: hub.connectedDeviceIDs.contains(device.id),
                                       security: hub.connectionSecurity[device.id]) {
                        pendingForget = device
                    }
                }
            }
        }
    }
}

private struct PhoneLinkDeviceRow: View {
    let device: PairedDevice
    let connected: Bool
    let security: LinkSecurity?
    let onForget: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").scaledFont(.system(size: 16)).foregroundStyle(AppShellTokens.secondaryInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).scaledFont(.callout.weight(.medium))
                Text(detail).scaledFont(.caption).foregroundStyle(connected ? .green : .secondary)
            }
            Spacer()
            Button("Forget…", action: onForget).controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private var detail: String {
        if connected {
            return security == .legacy
                ? "Connected now · without forward secrecy (update Orchestrator on the iPhone)"
                : "Connected now"
        }
        guard let seen = device.lastSeenAt else { return "Paired, never synced" }
        return "Last synced \(seen.formatted(.relative(presentation: .named)))"
    }
}
