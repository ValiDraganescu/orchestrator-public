import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Encrypt one file with age: to any of the operator's keys, saved
/// recipients and pasted public keys, or to a passphrase instead. Asks
/// where to save the `.age` file, then streams it there.
struct AgeEncryptSheet: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss
    let source: URL
    let toast: (String) -> Void

    @State private var chosen: Set<String> = []
    @State private var pasted = ""
    @State private var usePassphrase = false
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var armor = false
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Encrypt \u{201C}\(source.lastPathComponent)\u{201D}")
                    .scaledFont(.headline)
                Text(fileSize).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }

            Picker("", selection: $usePassphrase) {
                Text("To keys").tag(false)
                Text("With a passphrase").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if usePassphrase {
                passphraseFields
            } else {
                recipientPicker
            }

            Toggle("ASCII armor (a text file you can paste into a message)", isOn: $armor)
                .scaledFont(.callout)

            if let error {
                Text(error).scaledFont(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Encrypt\u{2026}") { chooseDestination() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canEncrypt || isWorking)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 520)
        .onAppear {
            // Your own keys by default, so you can open it yourself.
            chosen = Set(passwordVM.ageIdentities.map(\.id))
        }
    }

    private var recipientPicker: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            if !passwordVM.ageIdentities.isEmpty {
                section("Your keys", passwordVM.ageIdentities)
            }
            if !passwordVM.ageRecipients.isEmpty {
                section("Saved recipients", passwordVM.ageRecipients)
            }
            Text("Other public keys, one per line")
                .scaledFont(.caption.weight(.medium))
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextEditor(text: $pasted)
                .scaledFont(.system(size: 11).monospaced())
                .frame(height: 54)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(AppShellTokens.cardStroke))
            if !badLines.isEmpty {
                Text("Not an age public key: \(badLines.joined(separator: ", "))")
                    .scaledFont(.caption).foregroundStyle(.red)
                    .lineLimit(2)
            } else if !recipients.isEmpty, !includesOwnKey {
                Text("None of your keys is included: you won\u{2019}t be able to open this file yourself.")
                    .scaledFont(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func section(_ title: String, _ items: [PasswordEntry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).scaledFont(.caption.weight(.medium)).foregroundStyle(AppShellTokens.secondaryInk)
            ForEach(items) { item in
                Toggle(isOn: Binding(
                    get: { chosen.contains(item.id) },
                    set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } }
                )) {
                    HStack(spacing: AppShellTokens.paddingS) {
                        Text(item.title).scaledFont(.callout)
                        Text(item.username)
                            .scaledFont(.system(size: 10).monospaced())
                            .foregroundStyle(AppShellTokens.tertiaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var passphraseFields: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            SecureField("Passphrase", text: $passphrase)
            SecureField("Repeat passphrase", text: $confirmation)
            if !confirmation.isEmpty, confirmation != passphrase {
                Text("The passphrases don\u{2019}t match.").scaledFont(.caption).foregroundStyle(.red)
            }
            Text("Anyone with the passphrase can open the file. It isn\u{2019}t stored anywhere.")
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
        }
        .textFieldStyle(.roundedBorder)
    }

    // MARK: - Model

    private var pastedLines: [String] {
        pasted.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private var badLines: [String] {
        pastedLines.filter { AgeKeys.parseRecipient($0) == nil }
    }

    private var recipients: [String] {
        let picked = (passwordVM.ageIdentities + passwordVM.ageRecipients)
            .filter { chosen.contains($0.id) }.map(\.username)
        var seen = Set<String>()
        return (picked + pastedLines.filter { AgeKeys.parseRecipient($0) != nil }).filter { seen.insert($0).inserted }
    }

    private var includesOwnKey: Bool {
        let own = Set(passwordVM.ageIdentities.map(\.username))
        return recipients.contains { own.contains($0) }
    }

    private var canEncrypt: Bool {
        if usePassphrase { return !passphrase.isEmpty && passphrase == confirmation }
        return !recipients.isEmpty && badLines.isEmpty
    }

    private var fileSize: String {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    // MARK: - Run

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.lastPathComponent + ".age"
        panel.directoryURL = source.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.prompt = "Encrypt"
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            run(to: destination)
        }
    }

    private func run(to destination: URL) {
        isWorking = true
        error = nil
        let recipients = self.recipients
        let passphrase = usePassphrase ? self.passphrase : nil
        Task { @MainActor in
            do {
                try await passwordVM.ageEncrypt(source, to: destination, recipients: recipients,
                                                passphrase: passphrase, armor: armor)
                isWorking = false
                toast("Encrypted to \(destination.lastPathComponent)")
                dismiss()
            } catch {
                isWorking = false
                self.error = error.localizedDescription
            }
        }
    }
}
