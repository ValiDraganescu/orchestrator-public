import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Passwords ▸ Age ▸ Saved recipients: other people's age public keys,
/// named, to pick when encrypting.
struct AgeRecipientsCard: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    let toast: (String) -> Void

    @State private var isAdding = false
    @State private var newName = ""
    @State private var newKey = ""
    @State private var renaming: PasswordEntry?
    @State private var renameText = ""
    @State private var pendingDelete: PasswordEntry?

    var body: some View {
        Card(title: "Saved recipients", accessory: AnyView(addButton)) {
            if passwordVM.ageRecipients.isEmpty {
                Text("Save someone\u{2019}s public key (age1\u{2026}) to encrypt files for them.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppShellTokens.paddingL)
            } else {
                ForEach(passwordVM.ageRecipients) { recipient in
                    row(recipient)
                }
            }
        }
        .alert("Add Recipient", isPresented: $isAdding) {
            TextField("Name", text: $newName)
            TextField("age1\u{2026}", text: $newKey)
            Button("Cancel", role: .cancel) {}
            Button("Add") { add() }
        } message: {
            Text("Their age public key, as age-keygen prints it.")
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                if let renaming { passwordVM.renameAgeItem(renaming, to: renameText) }
                renaming = nil
            }
        }
        .alert(
            "Remove \u{201C}\(pendingDelete?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Cancel", role: .cancel) { pendingDelete = nil }
            Button("Remove", role: .destructive) {
                if let pendingDelete { passwordVM.deleteEntry(pendingDelete) }
                pendingDelete = nil
            }
        } message: {
            Text("Only the saved public key goes; files already encrypted for them are unaffected.")
        }
    }

    private var addButton: some View {
        Button {
            newName = ""
            newKey = NSPasteboard.general.string(forType: .string).flatMap {
                AgeKeys.parseRecipient($0) != nil ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            } ?? ""
            isAdding = true
        } label: {
            Label("Add\u{2026}", systemImage: "plus").scaledFont(.caption)
        }
        .buttonStyle(.borderless)
    }

    private func row(_ recipient: PasswordEntry) -> some View {
        KeyValueRow(
            icon: "person.crop.circle",
            label: recipient.title,
            value: recipient.username,
            valueFont: .system(size: 11).monospaced()
        ) {
            IconButton(symbol: "doc.on.doc", help: "Copy public key", hitZone: 26) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(recipient.username, forType: .string)
                toast("Copied \(recipient.title)\u{2019}s public key")
            }
            Menu {
                Button("Rename\u{2026}") {
                    renameText = recipient.title
                    renaming = recipient
                }
                Button("Remove\u{2026}", role: .destructive) { pendingDelete = recipient }
            } label: {
                Image(systemName: "ellipsis.circle").scaledFont(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func add() {
        do {
            let saved = try passwordVM.addAgeRecipient(name: newName, publicKey: newKey)
            toast("Saved \u{201C}\(saved.title)\u{201D}")
        } catch {
            toast(error.localizedDescription)
        }
    }
}
