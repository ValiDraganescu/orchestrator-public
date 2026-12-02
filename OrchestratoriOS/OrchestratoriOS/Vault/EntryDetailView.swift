import SwiftUI

/// Detail screen for a single entry. Opens in read-only preview —
/// username / password (reveal + copy) / URL / notes / live TOTP code /
/// custom fields. Secret fields stay sealed on the entry and are decrypted
/// only while shown (eye, Show notes, a visible plain field, one TOTP code)
/// or copied; Edit decrypts this one entry into the form, and leaving edit
/// mode drops it — so a tap can't accidentally mutate anything. An
/// explicit Edit button switches to the edit form (local `@State`
/// mirrors of every editable field, one `vm.saveEntry` write per Save
/// tap; per-keystroke writes would flood the link). New entries
/// (`startEditing: true`) skip straight to edit. Reusable subviews
/// (`LabeledTextField`, `TOTPDisplay`, `TOTPTick`) live in
/// `VaultComponents.swift`.
struct EntryDetailView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss
    let entryID: String
    let startEditing: Bool

    init(entryID: String, startEditing: Bool = false) {
        self.entryID = entryID
        self.startEditing = startEditing
        _isEditing = State(initialValue: startEditing)
    }

    @State private var isEditing: Bool
    @State private var title: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var url: String = ""
    @State private var notes: String = ""
    @State private var totpSecret: String = ""
    @State private var totpPeriod: Int = 30
    @State private var totpDigits: Int = 6
    @State private var enableTOTP: Bool = false
    @State private var revealPassword: Bool = false
    /// Hidden custom fields unmasked on this screen.
    /// Ciphertexts unmasked in the preview (password, hidden fields, notes).
    @State private var revealed: Set<String> = []
    /// Secret values as decrypted when editing began, to tell edits apart.
    /// Empty outside edit mode: the preview decrypts on demand.
    @State private var opened = OpenedSecrets()

    private struct OpenedSecrets: Equatable {
        var password = ""
        var notes = ""
        var totpSecret = ""
    }
    @State private var copyConfirmation: String?
    @State private var hasLoaded: Bool = false
    @State private var showDiscardConfirm: Bool = false

    var body: some View {
        Form {
            if let entry = entry {
                if isEditing {
                    editFields()
                    if enableTOTP, !totpSecret.isEmpty {
                        Section("One-Time Code") {
                            TOTPDisplay(
                                generate: { [totpSecret, totpPeriod, totpDigits] in
                                    TOTPGenerator.generate(secret: totpSecret, period: totpPeriod, digits: totpDigits)
                                },
                                period: totpPeriod
                            ) { code in
                                copy(code, label: "TOTP code copied")
                            }
                        }
                    }
                    customFields(for: entry)
                    EntryAttachmentsSection(entry: entry, notify: flash)
                    deleteAction(for: entry)
                } else {
                    previewFields(for: entry)
                    customFields(for: entry)
                    EntryAttachmentsSection(entry: entry, notify: flash)
                }
            } else {
                Section { Text("Entry not found.") }
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isEditing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { cancelEdit() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }
                        .disabled(entry == nil || !isDirty)
                }
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") {
                        loadFromEntry()
                        openSecrets()
                        isEditing = true
                    }
                }
            }
        }
        .onAppear {
            if !hasLoaded {
                loadFromEntry()
                // A new entry opens straight in edit mode.
                if startEditing { openSecrets() }
            }
        }
        .onDisappear {
            revealed = []
            // Never under an edit in progress (a picker sheet covering the
            // form must not wipe what's being typed).
            if !isEditing { dropSecrets() }
        }
        // A swipe-down on the sheet used to silently discard unsaved
        // edits (the field-loss the user reads as "my notes weren't
        // saved"). Block interactive dismissal while dirty; Cancel then
        // routes through an explicit discard confirmation.
        .interactiveDismissDisabled(isEditing && isDirty)
        .confirmationDialog(
            "Discard unsaved changes?",
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) { discardEdits() }
            Button("Keep Editing", role: .cancel) {}
        }
        .overlay(alignment: .bottom) {
            if let copyConfirmation {
                Text(copyConfirmation)
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: copyConfirmation)
    }

    private var entry: PasswordEntry? {
        vm.allEntries.first { $0.id == entryID }
    }

    private var navigationTitle: String {
        title.isEmpty ? "New Entry" : title
    }

    /// True iff any displayed field diverges from the loaded entry. Drives
    /// the Save button enablement so users can't tap into a no-op write.
    private var isDirty: Bool {
        guard let entry, hasLoaded else { return false }
        if entry.title != title { return true }
        if entry.username != username { return true }
        if opened.password != password { return true }
        if entry.url != url { return true }
        if opened.notes != notes { return true }
        let storedSecret = opened.totpSecret
        let liveSecret = enableTOTP ? totpSecret : ""
        if storedSecret != liveSecret { return true }
        if enableTOTP && entry.totpPeriod != totpPeriod { return true }
        if enableTOTP && entry.totpDigits != totpDigits { return true }
        if entry.hasTOTP != enableTOTP { return true }
        return false
    }

    /// Read-only landing view. Values come straight off the persisted
    /// entry, so nothing here can dirty or mutate it.
    @ViewBuilder
    private func previewFields(for entry: PasswordEntry) -> some View {
        Section("Details") {
            previewRow("Username", entry.username, copyLabel: "Username copied")
            HStack {
                Text("Password").foregroundStyle(.secondary)
                Spacer()
                let sealed = entry.passwordSealed ?? ""
                Text(revealed.contains(sealed) ? vm.reveal(sealed) : "••••••••")
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    toggle(sealed)
                } label: {
                    Image(systemName: revealed.contains(sealed) ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
                .disabled(sealed.isEmpty)
                Button {
                    copy(vm.reveal(sealed), label: "Password copied")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .disabled(sealed.isEmpty)
            }
            previewRow("URL", entry.url, copyLabel: "URL copied")
        }

        if let sealedNotes = entry.notesSealed, !sealedNotes.isEmpty {
            Section("Notes") {
                if revealed.contains(sealedNotes) {
                    Text(vm.reveal(sealedNotes)).textSelection(.enabled)
                    Button("Hide notes") { toggle(sealedNotes) }
                } else {
                    Button("Show notes") { toggle(sealedNotes) }
                }
            }
        }

        if entry.hasTOTP {
            Section("One-Time Code") {
                TOTPDisplay(generate: { [vm, entry] in vm.totpCode(for: entry) }, period: entry.totpPeriod) { code in
                    copy(code, label: "TOTP code copied")
                }
            }
        }
    }

    @ViewBuilder
    private func previewRow(_ label: String, _ value: String, copyLabel: String) -> some View {
        if !value.isEmpty {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button {
                    copy(value, label: copyLabel)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func editFields() -> some View {
        Section("Details") {
            LabeledTextField(label: "Title", text: $title)
            LabeledTextField(label: "Username", text: $username)
            HStack {
                Group {
                    if revealPassword {
                        TextField("Password", text: $password)
                    } else {
                        SecureField("Password", text: $password)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                Button {
                    revealPassword.toggle()
                } label: {
                    Image(systemName: revealPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
                Button {
                    password = PasswordGenerator.generate()
                } label: {
                    Image(systemName: "wand.and.stars")
                }
                .buttonStyle(.plain)
            }
            LabeledTextField(label: "URL", text: $url, keyboard: .URL)
        }

        Section("Notes") {
            TextEditor(text: $notes)
                .frame(minHeight: 80)
        }

        Section("One-Time Code") {
            Toggle("Enable TOTP", isOn: $enableTOTP)
            if enableTOTP {
                LabeledTextField(label: "Secret (Base32)", text: $totpSecret)
                Stepper("Period \(totpPeriod)s", value: $totpPeriod, in: 15...120, step: 15)
                Stepper("Digits \(totpDigits)", value: $totpDigits, in: 6...8)
            }
        }
    }

    @ViewBuilder
    private func customFields(for entry: PasswordEntry) -> some View {
        if !entry.customFields.isEmpty {
            Section("Custom fields") {
                ForEach(entry.customFields) { field in
                    HStack {
                        Text(field.key.isEmpty ? "Field" : field.key)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if field.isProtected {
                            let shown = revealed.contains(field.sealedValue)
                            Text(shown ? vm.reveal(field) : "••••••••")
                                .font(.body.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                toggle(field.sealedValue)
                            } label: {
                                Image(systemName: shown ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(vm.reveal(field))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Button {
                            copy(vm.reveal(field), label: "\(field.key) copied")
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func deleteAction(for entry: PasswordEntry) -> some View {
        Section {
            Button(role: .destructive) {
                vm.deleteEntry(entry)
                dismiss()
            } label: {
                Label("Delete entry", systemImage: "trash")
            }
        }
    }

    private func loadFromEntry() {
        guard let entry else { return }
        title = entry.title
        username = entry.username
        url = entry.url
        totpPeriod = entry.totpPeriod
        totpDigits = entry.totpDigits
        enableTOTP = entry.hasTOTP
        hasLoaded = true
    }

    private func save() {
        guard let entry else { return }
        entry.title = title.trimmingCharacters(in: .whitespaces)
        entry.username = username
        // Seal only what changed, so untouched fields keep their ciphertext.
        if password != opened.password { entry.passwordSealed = vm.seal(password) }
        entry.url = url
        if notes != opened.notes { entry.notesSealed = vm.seal(notes) }
        let newTOTP = enableTOTP ? totpSecret.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !enableTOTP {
            entry.totpSecretSealed = nil
        } else if newTOTP != opened.totpSecret {
            entry.totpSecretSealed = vm.seal(newTOTP)
        }
        entry.totpPeriod = totpPeriod
        entry.totpDigits = totpDigits
        vm.saveEntry(entry)
        isEditing = false
        dropSecrets()
    }

    /// Editing begins: decrypt this entry's secrets into the form.
    private func openSecrets() {
        guard let entry else { return }
        opened = OpenedSecrets(
            password: vm.reveal(.password, of: entry),
            notes: vm.reveal(.notes, of: entry),
            totpSecret: vm.reveal(.totpSecret, of: entry))
        password = opened.password
        notes = opened.notes
        totpSecret = opened.totpSecret
    }

    /// Editing ends: the form's plaintext goes.
    private func dropSecrets() {
        opened = OpenedSecrets()
        password = ""
        notes = ""
        totpSecret = ""
        revealPassword = false
    }

    private func toggle(_ sealed: String) {
        guard !sealed.isEmpty else { return }
        if revealed.contains(sealed) { revealed.remove(sealed) } else { revealed.insert(sealed) }
    }

    /// Cancel tap: dirty edits require an explicit discard confirmation;
    /// a clean form falls straight through to the old behaviour.
    private func cancelEdit() {
        if isDirty {
            showDiscardConfirm = true
        } else {
            discardEdits()
        }
    }

    private func discardEdits() {
        if startEditing {
            // Fresh entry from the + button — nothing worth previewing.
            dismiss()
        } else {
            loadFromEntry() // revert unsaved edits
            dropSecrets()
            isEditing = false
        }
    }

    private func copy(_ value: String, label: String) {
        SecureClipboard.shared.copy(value)
        flash(label)
    }

    /// A short confirmation pill at the bottom of the screen.
    private func flash(_ label: String) {
        copyConfirmation = label
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                if copyConfirmation == label { copyConfirmation = nil }
            }
        }
    }

}
