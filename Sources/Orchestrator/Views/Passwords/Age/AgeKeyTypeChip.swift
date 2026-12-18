import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Which kind of age key a public key is: post-quantum (`age1pq1…`,
/// ML-KEM-768 + X25519) or classic (`age1…`, X25519). Shown beside a key's
/// name in the keys and recipients cards and the encrypt sheet.
struct AgeKeyTypeChip: View {
    let publicKey: String

    var body: some View {
        if AgeKeys.isPostQuantum(publicKey) {
            Chip(label: "Post-quantum", color: .green, icon: "atom", size: .compact)
                .help("ML-KEM-768 + X25519 (age1pq1\u{2026}): safe against future quantum computers")
        } else {
            Chip(label: "Classic", color: .secondary, style: .outlined, size: .compact)
                .help("X25519 (age1\u{2026}). Can\u{2019}t be combined with post-quantum keys in one file.")
        }
    }
}
