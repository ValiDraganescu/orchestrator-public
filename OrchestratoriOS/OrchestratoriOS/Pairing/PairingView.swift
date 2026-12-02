import SwiftUI

/// Initial screen shown while the app isn't paired with a Mac. Launches the
/// QR scanner; `PairingViewModel` + `AppState.adoptPairing` connect to the
/// Mac and flip the root flag.
struct PairingView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var vm = PairingViewModel()

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                header

                actionButton

                if case .failure(let message) = vm.state {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                Spacer()
            }
            .padding(20)
            .navigationTitle("Pair with your Mac")
            .fullScreenCover(isPresented: scannerBinding) {
                QRScannerView(
                    onScanned: { code in
                        Task { await vm.redeem(scanned: code, appState: appState) }
                    },
                    onCancel: { vm.cancelScanning() }
                )
                .ignoresSafeArea()
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Connect to Orchestrator")
                .font(.title2.weight(.semibold))
            Text("On the Mac, open Orchestrator → Settings → iPhone and choose Pair iPhone…, then scan the code. Keep this iPhone on the same Wi-Fi as the Mac — that's how the two stay in sync.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var actionButton: some View {
        Button {
            vm.startScanning()
        } label: {
            HStack {
                if case .connecting = vm.state {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
                Text(buttonLabel)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(disableAction)
    }

    private var buttonLabel: String {
        switch vm.state {
        case .scanning: return "Scanning…"
        case .connecting(let mac): return "Connecting to \(mac)…"
        default: return "Scan QR code"
        }
    }

    private var disableAction: Bool {
        switch vm.state {
        case .connecting, .scanning: return true
        default: return false
        }
    }

    private var scannerBinding: Binding<Bool> {
        Binding(
            get: { if case .scanning = vm.state { return true } else { return false } },
            set: { newValue in
                if !newValue, case .scanning = vm.state { vm.cancelScanning() }
            }
        )
    }
}
