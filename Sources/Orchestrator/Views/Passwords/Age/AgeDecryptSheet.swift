import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Decrypt one age file: pick the key (or try them all), or type the
/// passphrase when the file was made with one. View opens it in the app
/// from memory (no plaintext on disk); Save Decrypted… asks where.
struct AgeDecryptSheet: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss
    let source: URL
    let header: Age.HeaderInfo
    let toast: (String) -> Void

    /// nil = try every key.
    @State private var keyID: String?
    @State private var passphrase = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Decrypt \u{201C}\(source.lastPathComponent)\u{201D}")
                    .scaledFont(.headline)
                Text(summary).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }

            if header.isPassphrase {
                SecureField("Passphrase", text: $passphrase)
                    .textFieldStyle(.roundedBorder)
            } else if passwordVM.ageIdentities.isEmpty {
                Text("You have no age keys yet. Generate or import the key this file was encrypted to.")
                    .scaledFont(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Key", selection: $keyID) {
                    Text("Try all my keys").tag(String?.none)
                    Divider()
                    ForEach(passwordVM.ageIdentities) { key in
                        Text(key.title).tag(Optional(key.id))
                    }
                }
            }

            if let error {
                Text(error).scaledFont(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Decrypted\u{2026}") { chooseDestination() }
                    .disabled(!canDecrypt || isWorking)
                Button("View") { view() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canDecrypt || isWorking)
                    .help("Open it here, decrypted in memory only, until you close it")
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 480)
    }

    private var summary: String {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        let keys = header.x25519Count + header.postQuantumCount
        let kind = header.postQuantumCount == 0 ? "" : header.x25519Count == 0 ? "post-quantum " : ""
        let how = header.isPassphrase
            ? "encrypted with a passphrase"
            : "encrypted to \(keys) \(kind)key\(keys == 1 ? "" : "s")"
        return "\(bytes), \(how)\(header.isArmored ? ", armored" : "")"
    }

    private var canDecrypt: Bool {
        header.isPassphrase ? !passphrase.isEmpty : !passwordVM.ageIdentities.isEmpty
    }

    private var keys: [PasswordEntry] {
        guard let keyID else { return [] }
        return passwordVM.ageIdentities.filter { $0.id == keyID }
    }

    private func view() {
        isWorking = true
        error = nil
        Task { @MainActor in
            do {
                try await passwordVM.ageOpen(source, keys: keys, passphrase: header.isPassphrase ? passphrase : nil)
                isWorking = false
                dismiss()
            } catch {
                isWorking = false
                self.error = error.localizedDescription
            }
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = PasswordManagerViewModel.decryptedName(source)
        panel.directoryURL = source.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        panel.message = "The decrypted file is written here."
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            save(to: destination)
        }
    }

    private func save(to destination: URL) {
        isWorking = true
        error = nil
        Task { @MainActor in
            do {
                let opener = try await passwordVM.ageDecrypt(source, to: destination, keys: keys,
                                                             passphrase: header.isPassphrase ? passphrase : nil)
                isWorking = false
                toast("Decrypted with \(opener) to \(destination.lastPathComponent)")
                dismiss()
            } catch {
                isWorking = false
                self.error = error.localizedDescription
            }
        }
    }
}
