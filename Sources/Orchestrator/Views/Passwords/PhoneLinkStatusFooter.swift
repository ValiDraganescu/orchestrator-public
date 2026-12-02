import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Passwords sidebar's bottom strip: whether the vault reaches the
/// iPhone (`PhoneLinkHub`). Click → Settings → iPhone.
struct PhoneLinkStatusFooter: View {
    @ObservedObject private var hub = PhoneLinkHub.shared
    @Environment(\.openSettings) private var openSettings

    private var paired: [PairedDevice] { hub.devices.filter(\.isConfirmed) }

    var body: some View {
        StatusFooter(dotColor: dotColor, label: label, detail: detail) {
            IconButton(symbol: "gearshape", help: "Settings → iPhone") {
                UserDefaults.standard.set(SettingsTab.iphone.rawValue, forKey: SettingsTab.storageKey)
                openSettings()
            }
        }
    }

    private var connected: [PairedDevice] { paired.filter { hub.connectedDeviceIDs.contains($0.id) } }

    private var label: String {
        if let device = connected.first { return "\(device.name) connected" }
        if paired.isEmpty { return "No iPhone paired" }
        return "iPhone not connected"
    }

    private var detail: String? {
        guard connected.isEmpty, let seen = paired.compactMap(\.lastSeenAt).max() else { return nil }
        return "synced \(seen.formatted(.relative(presentation: .named)))"
    }

    private var dotColor: Color {
        if !connected.isEmpty { return AppShellTokens.successDot }
        return paired.isEmpty ? Color.secondary : Color.orange
    }
}
