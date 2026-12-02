import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import OrchestratorCore
import OrchestratorShared
import SwiftUI
import OrchestratorUI

/// The pairing QR: `PhoneLinkHub.beginPairing` mints a device id + secret
/// and this renders the `LinkPairingCode` the phone scans. Closes itself
/// once the phone's first hello lands (the hub clears `pendingPairing`);
/// closing it early drops the unfinished pairing.
struct PhoneLinkPairingSheet: View {
    @ObservedObject private var hub = PhoneLinkHub.shared
    @Environment(\.dismiss) private var dismiss

    @State private var code: LinkPairingCode?
    @State private var qrImage: NSImage?
    @State private var errorMessage: String?
    @State private var paired = false

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Pair iPhone").scaledFont(.headline)
                Spacer()
                Button(paired ? "Done" : "Cancel") { close() }
            }
            if paired {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .scaledFont(.system(size: 44))
                        .foregroundStyle(.green)
                    Text("Paired with \(code.flatMap { c in hub.devices.first { $0.id == c.deviceID }?.name } ?? "your iPhone")")
                        .scaledFont(.callout.weight(.medium))
                }
                .frame(maxHeight: .infinity)
            } else if let errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .scaledFont(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text(errorMessage).scaledFont(.callout).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await generate() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxHeight: .infinity)
            } else if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 260, height: 260)
                    .padding(8)
                    .background(Color.white, in: Rectangle())
                    .cornerRadius(8)
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the iPhone…").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
                Text("Open Orchestrator on the iPhone and scan this code. The phone must be on the same Wi-Fi as this Mac. The code works once and expires in 15 minutes.")
                    .scaledFont(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.large).frame(maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(width: 360, height: 460)
        .task { await generate() }
        .onChange(of: hub.pendingPairing) { _, pending in
            if pending == nil, let code, hub.devices.contains(where: { $0.id == code.deviceID && $0.isConfirmed }) {
                paired = true
            }
        }
    }

    private func generate() async {
        errorMessage = nil
        guard let code = await hub.beginPairing() else {
            errorMessage = AppFlavor.isLab
                ? "Pairing is off in Orchestrator Lab."
                : "This Mac couldn't start listening on the network (\(hub.listenerState))."
            return
        }
        self.code = code
        qrImage = await Self.renderQR(code.qrString())
    }

    private func close() {
        if !paired { hub.cancelPairing() }
        dismiss()
    }

    private nonisolated static func renderQR(_ text: String) async -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
