import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Passwords ▸ Age ▸ Your keys: named age key pairs. The public key shows
/// and copies freely; the secret key stays sealed and is decrypted only
/// for the eye, a copy or an export. Generate makes a new pair
/// (post-quantum by default; its menu offers a classic X25519 one), Import
/// reads an `age-keygen` key file (either kind).
struct AgeKeysCard: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    let toast: (String) -> Void

    /// Ciphertexts of the secrets the operator unmasked (cleared on leave).
    @State private var revealed: Set<String> = []
    @State private var naming: AgeNamePrompt?
    @State private var pendingDelete: PasswordEntry?

    var body: some View {
        Card(title: "Your keys", accessory: AnyView(accessory)) {
            if passwordVM.ageIdentities.isEmpty {
                Text("No keys yet. Generate one, or import an age-keygen key file.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppShellTokens.paddingL)
            } else {
                ForEach(passwordVM.ageIdentities) { key in
                    row(key)
                }
            }
        }
        .onDisappear { revealed = [] }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.text ?? "" }, set: { naming?.text = $0 }))
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming?.confirm ?? "OK") { commitName() }
        } message: {
            Text(naming?.message ?? "")
        }
        .alert(
            "Delete \u{201C}\(pendingDelete?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Cancel", role: .cancel) { pendingDelete = nil }
            Button("Delete", role: .destructive) {
                if let pendingDelete { passwordVM.deleteEntry(pendingDelete) }
                pendingDelete = nil
            }
        } message: {
            Text("Files encrypted only to this key can't be opened without it. Export it first if you may need it. It's removed on this Mac and on your iPhone.")
        }
    }

    private var accessory: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Button {
                importKeyFile()
            } label: {
                Label("Import\u{2026}", systemImage: "square.and.arrow.down").scaledFont(.caption)
            }
            .buttonStyle(.borderless)
            Menu {
                Button("Post-Quantum Key\u{2026} (Recommended)") {
                    naming = AgeNamePrompt(kind: .generate(postQuantum: true), text: "")
                }
                Button("Classic X25519 Key\u{2026}") {
                    naming = AgeNamePrompt(kind: .generate(postQuantum: false), text: "")
                }
            } label: {
                Label("Generate\u{2026}", systemImage: "plus").scaledFont(.caption)
            } primaryAction: {
                naming = AgeNamePrompt(kind: .generate(postQuantum: true), text: "")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Generate a post-quantum key pair (the arrow offers a classic X25519 one)")
        }
    }

    private func row(_ key: PasswordEntry) -> some View {
        let sealed = key.passwordSealed ?? ""
        let shown = !sealed.isEmpty && revealed.contains(sealed)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key.horizontal")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(key.title).scaledFont(.system(size: 13, weight: .medium))
                    AgeKeyTypeChip(publicKey: key.username)
                }
                Text(key.username)
                    .scaledFont(.system(size: 11).monospaced())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if shown {
                    Text(passwordVM.reveal(sealed))
                        .scaledFont(.system(size: 11).monospaced())
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: AppShellTokens.paddingS)
            IconButton(symbol: "doc.on.doc", help: "Copy public key", hitZone: 26) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(key.username, forType: .string)
                toast("Copied \(key.title)\u{2019}s public key")
            }
            IconButton(symbol: shown ? "eye.slash" : "eye", help: shown ? "Hide secret key" : "Show secret key", hitZone: 26) {
                if shown { revealed.remove(sealed) } else { revealed.insert(sealed) }
            }
            Menu {
                Button("Copy Secret Key") {
                    SecureClipboard.shared.copy(passwordVM.reveal(sealed))
                    toast("Copied secret key \u{2014} clears in 30s")
                }
                Button("Export Key File\u{2026}") { export(key) }
                Divider()
                Button("Rename\u{2026}") { naming = AgeNamePrompt(kind: .rename(key), text: key.title) }
                Button("Delete\u{2026}", role: .destructive) { pendingDelete = key }
            } label: {
                Image(systemName: "ellipsis.circle").scaledFont(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }

    // MARK: - Actions

    private func commitName() {
        guard let prompt = naming else { return }
        naming = nil
        switch prompt.kind {
        case .generate(let postQuantum):
            if let key = passwordVM.createAgeKey(name: prompt.text, postQuantum: postQuantum) {
                toast("Generated \u{201C}\(key.title)\u{201D}")
            }
        case .rename(let entry):
            passwordVM.renameAgeItem(entry, to: prompt.text)
        }
    }

    private func importKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.message = "Pick an age-keygen key file (AGE-SECRET-KEY-1\u{2026} or AGE-SECRET-KEY-PQ-1\u{2026})."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                toast("Couldn't read \(url.lastPathComponent)")
                return
            }
            let added = passwordVM.importAgeKeyFile(text, name: url.deletingPathExtension().lastPathComponent)
            if added > 0 {
                toast(added == 1 ? "Imported 1 key" : "Imported \(added) keys")
            } else if AgeKeys.parseKeyFile(text).isEmpty {
                toast("No age secret keys in \(url.lastPathComponent)")
            } else {
                toast("Those keys are already in the vault")
            }
        }
    }

    private func export(_ key: PasswordEntry) {
        guard let text = passwordVM.ageKeyFile(key) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(key.title).txt"
        panel.prompt = "Export"
        panel.message = "The secret key is saved unencrypted in this file. Keep it somewhere safe."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: [.atomic])
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                toast("Exported \(key.title) to \(url.lastPathComponent)")
            } catch {
                toast("Couldn't export: \(error.localizedDescription)")
            }
        }
    }
}

/// The name alert for Generate / Rename (keys and recipients).
struct AgeNamePrompt {
    enum Kind {
        case generate(postQuantum: Bool)
        case rename(PasswordEntry)
    }

    let kind: Kind
    var text: String

    var title: String {
        if case .generate(let postQuantum) = kind {
            return postQuantum ? "New Post-Quantum Key Pair" : "New Classic Key Pair"
        }
        return "Rename"
    }

    var confirm: String {
        if case .generate = kind { return "Generate" }
        return "Rename"
    }

    var message: String {
        if case .generate(let postQuantum) = kind {
            let what = postQuantum
                ? "ML-KEM-768 + X25519 (age1pq1\u{2026}), safe against future quantum computers; needs age 1.3 or later to open."
                : "X25519 (age1\u{2026}), for tools older than age 1.3."
            return "\(what) Name the key, e.g. \u{201C}Personal\u{201D} or \u{201C}Backups\u{201D}."
        }
        return ""
    }
}
