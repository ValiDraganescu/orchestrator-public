import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Passwords ▸ ⊕ menu ▸ Vault Encryption…: what the vault is sealed with,
/// and the two key changes (`PasswordManagerViewModel+VaultKey`): upgrade a
/// generation-1 vault, or switch a generation-2 one back. Both back the
/// vault and the hub up first and need the master password; the iPhone
/// follows at its next unlock. Hoisted by `PasswordsDetail`.
struct VaultEncryptionSheet: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var error: String?
    @State private var done: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("Vault Encryption")
                .scaledFont(.title3.weight(.semibold))

            if let status = passwordVM.vaultEncryption {
                statusRows(status)
                Divider()
                action(status)
            } else {
                Text("Unlock the vault to see its encryption.")
                    .scaledFont(.body)
                    .foregroundStyle(.secondary)
            }

            if let notice = passwordVM.vaultKeyNotice {
                Text(notice).scaledFont(.callout).foregroundStyle(.orange)
            }
            if let error {
                Text(error).scaledFont(.callout).foregroundStyle(.red)
            }
            if let done {
                Text(done).scaledFont(.callout).foregroundStyle(.green)
            }

            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(passwordVM.vaultKeyChangeRunning)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 500, height: 440)
    }

    @ViewBuilder
    private func statusRows(_ status: VaultEncryptionStatus) -> some View {
        Grid(alignment: .leading, horizontalSpacing: AppShellTokens.paddingL, verticalSpacing: AppShellTokens.paddingS) {
            row("Fields", status.fieldCipher + (status.generation == 2 ? " (authenticated)" : " (not authenticated)"))
            row("Vault key", status.generation == 2 ? "Random 256-bit key, wrapped with AES-256-GCM" : "Derived from the master password")
            row(status.generation == 2 ? "Wrapping key" : "Derivation", status.keyDerivation)
            if let id = status.keyID { row("Key id", id) }
            if let until = status.legacyUntil, until > Date() {
                row("Previous key", "Still opened until \(until.formatted(date: .abbreviated, time: .omitted))")
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).scaledFont(.callout).foregroundStyle(.secondary)
            Text(value).scaledFont(.callout).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func action(_ status: VaultEncryptionStatus) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text(status.generation == 2
                 ? "Switching back re-encrypts every value with the previous key and cipher (AES-256-CBC). Do it before installing an Orchestrator build older than this upgrade. The vault stays on the previous format until you upgrade again here."
                 : "Upgrading re-encrypts every value with AES-256-GCM under a new random key, protected by Argon2id at 256 MiB.")
                .scaledFont(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text("The vault and the iPhone sync store are backed up first. The iPhone switches at its next unlock.")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                SecureField("Master password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { run(status) }
                if passwordVM.vaultKeyChangeRunning {
                    ProgressView().controlSize(.small)
                }
                Button(status.generation == 2 ? "Switch Back" : "Upgrade") { run(status) }
                    .disabled(password.isEmpty || passwordVM.vaultKeyChangeRunning)
            }
        }
    }

    private func run(_ status: VaultEncryptionStatus) {
        guard !password.isEmpty, !passwordVM.vaultKeyChangeRunning else { return }
        error = nil
        done = nil
        let typed = password
        Task {
            do {
                if status.generation == 2 {
                    try await passwordVM.revertVaultKey(password: typed)
                    done = "Switched back to the previous encryption."
                } else {
                    try await passwordVM.upgradeVaultKey(password: typed)
                    done = "Upgraded. Every entry and attachment is being sent to the iPhone again."
                }
                password = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
