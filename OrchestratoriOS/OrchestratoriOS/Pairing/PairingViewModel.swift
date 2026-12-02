import Foundation
import UIKit

/// Turns a scanned pairing QR (`LinkPairingCode`, shown by the Mac in
/// Settings → iPhone) into a pairing: store the secret, connect to the Mac
/// on the local network and say hello. `AppState.adoptPairing` does the
/// work; this only drives the screen.
@MainActor
final class PairingViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case scanning
        case connecting(macName: String)
        case failure(message: String)
    }

    @Published var state: State = .idle

    func startScanning() {
        state = .scanning
    }

    func cancelScanning() {
        if case .scanning = state { state = .idle }
    }

    func redeem(scanned raw: String, appState: AppState) async {
        guard let code = LinkPairingCode.parse(raw),
              let config = LinkClient.Config(pairing: code, deviceName: UIDevice.current.name) else {
            state = .failure(message: "Not an Orchestrator pairing QR. Open Settings → iPhone on the Mac and choose Pair iPhone….")
            return
        }
        state = .connecting(macName: code.macName)
        switch await appState.adoptPairing(config) {
        case .success:
            state = .idle
        case .failure(let error):
            state = .failure(message: error.message)
        }
    }
}
