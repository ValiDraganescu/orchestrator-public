import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Edit / create form for a real `PasswordEntry`. Hoisted by
/// `PasswordsDetail` so the sheet is owned by the container and not by
/// a row inside a list (see CLAUDE.md "Sheet hoisting").
///
/// Provides field set: title, username,
/// password (with show/generate), URL, TOTP toggle + secret/period/digits,
/// notes, custom fields (plain or hidden: a hidden one is a further
/// password row, masked with its own show/generate). Calls `passwordVM.saveEntry(_:)` on save and
/// `saveCustomField` / `deleteCustomField` for the custom fields.
///
/// Opening the sheet decrypts this one entry's secret fields into its
/// state (`loaded` keeps the opened values to tell what changed); Save
/// seals what changed; closing the sheet drops the plaintext.
struct EntryEditSheet: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss

    /// The entry being edited. For "Create new" callers should hand in a
    /// freshly-built `PasswordEntry()` and pass `isNew: true`. Save will
    /// always go through `saveEntry`, which is upsert-shaped server-side.
    let entry: PasswordEntry
    let isNew: Bool
    /// Duplicate: `entry` is a new, unsaved entry and the form opens with
    /// this entry's values (title + " copy"; secrets opened and sealed again
    /// on Save; custom fields as new fields; attachments and project shares
    /// not copied). Nothing is saved until Save.
    var duplicateOf: PasswordEntry? = nil
    /// Called with the entry's id after Save.
    var onSaved: ((String) -> Void)? = nil

    @State private var title: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var url: String = ""
    @State private var notes: String = ""
    @State private var totpSecret: String = ""
    @State private var totpPeriod: Int = 30
    @State private var totpDigits: Int = 6
    @State private var enableTOTP: Bool = false
    @State private var showPassword: Bool = false
    @State private var favorite: Bool = false
    @State private var tags: [String] = []
    @State private var newTagDraft: String = ""

    /// Local working copy of custom fields. Mutations are flushed to the
    /// vault via `passwordVM.saveCustomField` / `deleteCustomField` on
    /// Save so the edit sheet feels transactional.
    ///
    /// We mirror the model into a struct so SwiftUI's `$array` binding
    /// can drive TextFields; `CustomField` is a class, and class
    /// mutations don't repaint without an `ObservableObject` hop.
    @State private var customFields: [CustomFieldDraft] = []
    /// Custom-field IDs deleted in this session; we wait until Save to
    /// actually delete so Cancel can roll the change back.
    @State private var deletedFieldIDs: Set<String> = []
    /// Hidden custom fields the user has unmasked in this sheet.
    @State private var revealedFieldIDs: Set<String> = []

    @State private var showDiscardConfirm: Bool = false

    /// The secret values as opened, to tell edits from untouched fields.
    private struct Opened: Equatable {
        var password = ""
        var notes = ""
        var totpSecret = ""
        var fields: [CustomFieldDraft] = []
    }
    @State private var opened = Opened()

    /// True iff any edited field diverges from the entry as loaded.
    /// Gates the Cancel/Esc discard confirmation so a clean form still
    /// dismisses instantly.
    private var isDirty: Bool {
        if title != entry.title { return true }
        if username != entry.username { return true }
        if password != opened.password { return true }
        if url != entry.url { return true }
        if notes != opened.notes { return true }
        let storedSecret = opened.totpSecret
        let liveSecret = enableTOTP ? totpSecret : ""
        if storedSecret != liveSecret { return true }
        if enableTOTP != entry.hasTOTP { return true }
        if enableTOTP && entry.totpPeriod != totpPeriod { return true }
        if enableTOTP && entry.totpDigits != totpDigits { return true }
        if favorite != entry.favorite { return true }
        if tags != entry.tags { return true }
        if !newTagDraft.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if !deletedFieldIDs.isEmpty { return true }
        if customFields != opened.fields { return true }
        return false
    }

    /// Lightweight value-type draft for the editor. Maps back to a real
    /// `CustomField` on save (`isExisting` decides upsert vs. create).
    struct CustomFieldDraft: Identifiable, Hashable {
        let id: String
        var key: String
        var value: String
        var isProtected: Bool
        let isExisting: Bool

        init(id: String = UUID().uuidString, key: String = "", value: String = "",
             isProtected: Bool = false, isExisting: Bool = false) {
            self.id = id
            self.key = key
            self.value = value
            self.isProtected = isProtected
            self.isExisting = isExisting
        }

        init(_ field: CustomField, value: String) {
            self.init(id: field.id, key: field.key, value: value,
                      isProtected: field.isProtected, isExisting: true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    titleField
                    usernameField
                    passwordField
                    urlField
                    totpSection
                    notesField
                    flagsSection
                    tagsSection
                    customFieldsSection
                }
                .padding(AppShellTokens.paddingXL)
            }
            Divider()
            footer
        }
        .frame(width: 540, height: 640)
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .onAppear { loadFromEntry() }
        // Dirty edits never dismiss silently: Cancel and Esc route
        // through an explicit discard confirmation instead.
        .interactiveDismissDisabled(isDirty)
        .confirmationDialog(
            "Discard unsaved changes?",
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack {
            Text(duplicateOf != nil ? "Duplicate Entry" : isNew ? "New Entry" : "Edit Entry")
                .scaledFont(.title3.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    private var footer: some View {
        HStack {
            Button("Cancel") {
                if isDirty {
                    showDiscardConfirm = true
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.cancelAction)
            Spacer()
            Button("Save") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    private var titleField: some View {
        formRow("Title") {
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var usernameField: some View {
        formRow("Username") {
            TextField("Username", text: $username)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var passwordField: some View {
        formRow("Password") {
            HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
                // Multi-line editor so values that span lines (recovery-code
                // blocks, SSH keys) keep their newlines on both display AND
                // save — a single-line TextField/SecureField clips the value
                // visually and collapses newlines on edit. When hidden we mask
                // with a dot overlay over a disabled copy of the same editor,
                // so toggling visibility never mutates or flattens the text.
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $password)
                        .scaledFont(.body.monospaced())
                        .opacity(showPassword ? 1 : 0)
                        .accessibilityHidden(!showPassword)
                    if !showPassword {
                        // Mask: one bullet per non-newline character, newlines
                        // preserved so the masked shape mirrors the real value.
                        Text(Self.maskPreservingNewlines(password))
                            .scaledFont(.body.monospaced())
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 60, maxHeight: 140)
                .padding(AppShellTokens.paddingXS)
                .background(AppShellTokens.panelBackground, in: Rectangle())
                .cornerRadius(AppShellTokens.radiusSmall)

                VStack(spacing: AppShellTokens.paddingS) {
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    Button {
                        password = Self.generatePassword()
                    } label: {
                        Label("Generate", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    /// Replaces every non-newline character with a bullet, leaving `\n`
    /// intact — so the masked preview keeps the same line structure as the
    /// stored value (a recovery-code block masks as several rows of dots,
    /// not one long line).
    static func maskPreservingNewlines(_ value: String) -> String {
        String(value.map { $0 == "\n" ? "\n" : "•" })
    }

    private var urlField: some View {
        formRow("URL") {
            TextField("URL", text: $url)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var totpSection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Toggle("Enable TOTP", isOn: $enableTOTP)
            if enableTOTP {
                formRow("Secret (Base32)") {
                    TextField("Secret (Base32)", text: $totpSecret)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: AppShellTokens.paddingL) {
                    Stepper("Period \(totpPeriod)s", value: $totpPeriod, in: 15...120, step: 15)
                    Stepper("Digits \(totpDigits)", value: $totpDigits, in: 6...8)
                }
            }
        }
    }

    private var notesField: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            Text("Notes")
                .scaledFont(.callout.monospaced())
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextEditor(text: $notes)
                .scaledFont(.body)
                .frame(minHeight: 100)
                .padding(AppShellTokens.paddingXS)
                .background(AppShellTokens.panelBackground, in: Rectangle())
                .cornerRadius(AppShellTokens.radiusSmall)
        }
    }

    private var flagsSection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Toggle("Favorite", isOn: $favorite)
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text("Tags")
                .scaledFont(.callout.monospaced())
                .foregroundStyle(AppShellTokens.secondaryInk)
            HStack(spacing: 6) {
                ForEach(Array(tags.enumerated()), id: \.element) { _, tag in
                    HStack(spacing: 4) {
                        Text(tag)
                            .scaledFont(.caption.monospaced())
                        Button {
                            tags.removeAll { $0 == tag }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .scaledFont(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppShellTokens.panelBackground, in: Rectangle())
                    .cornerRadius(10)
                }
                TextField("Add tag", text: $newTagDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 140)
                    .onSubmit(commitTagDraft)
                Button("Add", action: commitTagDraft)
                    .disabled(newTagDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
            }
        }
    }

    private func commitTagDraft() {
        let raw = newTagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !tags.contains(raw) {
            tags.append(raw)
        }
        newTagDraft = ""
    }

    private var customFieldsSection: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingL) {
                Text("Custom Fields")
                    .scaledFont(.callout.monospaced())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Spacer()
                Button {
                    customFields.append(CustomFieldDraft())
                } label: {
                    Label("Add Field", systemImage: "plus")
                        .scaledFont(.caption)
                }
                .buttonStyle(.borderless)
                Button {
                    customFields.append(CustomFieldDraft(isProtected: true))
                } label: {
                    Label("Add Password", systemImage: "key")
                        .scaledFont(.caption)
                }
                .buttonStyle(.borderless)
                .help("Add a hidden field: masked like the password, with its own show and generate")
            }
            ForEach($customFields) { $field in
                customFieldRow($field)
            }
        }
    }

    private func customFieldRow(_ field: Binding<CustomFieldDraft>) -> some View {
        let draft = field.wrappedValue
        let revealed = revealedFieldIDs.contains(draft.id)
        return HStack(spacing: AppShellTokens.paddingS) {
            TextField(draft.isProtected ? "Name" : "Key", text: field.key)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 140)
            Group {
                if draft.isProtected && !revealed {
                    SecureField("Value", text: field.value)
                } else {
                    TextField("Value", text: field.value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .scaledFont(draft.isProtected ? .body.monospaced() : .body)
            if draft.isProtected {
                Button {
                    if revealed { revealedFieldIDs.remove(draft.id) } else { revealedFieldIDs.insert(draft.id) }
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide value" : "Show value")
                Button {
                    field.wrappedValue.value = Self.generatePassword()
                } label: {
                    Image(systemName: "wand.and.stars")
                }
                .buttonStyle(.borderless)
                .help("Generate a password")
            }
            Button {
                field.wrappedValue.isProtected.toggle()
            } label: {
                Image(systemName: draft.isProtected ? "lock.fill" : "lock.open")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(draft.isProtected ? Color.accentColor : Color.secondary)
            .help(draft.isProtected ? "Hidden: shown masked. Click to make it a plain field" : "Plain: shown as text. Click to hide it like a password")
            Button {
                if draft.isExisting {
                    deletedFieldIDs.insert(draft.id)
                }
                revealedFieldIDs.remove(draft.id)
                customFields.removeAll { $0.id == draft.id }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func formRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            Text(label)
                .scaledFont(.callout.monospaced())
                .foregroundStyle(AppShellTokens.secondaryInk)
            content()
        }
    }

    private func loadFromEntry() {
        let source = duplicateOf ?? entry
        title = duplicateOf == nil ? source.title : "\(source.title) copy"
        username = source.username
        // The one decrypt for this edit: this entry's secrets (or, for a
        // duplicate, the original's), held only while the sheet is open.
        let values = Opened(
            password: passwordVM.reveal(.password, of: source),
            notes: passwordVM.reveal(.notes, of: source),
            totpSecret: passwordVM.reveal(.totpSecret, of: source),
            fields: source.customFields.map { CustomFieldDraft($0, value: passwordVM.reveal($0)) }
        )
        if duplicateOf == nil {
            opened = values
            customFields = values.fields
        } else {
            // Nothing is stored yet: every value counts as changed, so Save
            // seals each one afresh, and the fields get ids of their own.
            opened = Opened()
            let live = Set(source.customFields.filter { !$0.isDeleted }.map(\.id))
            customFields = values.fields.filter { live.contains($0.id) }.map {
                CustomFieldDraft(key: $0.key, value: $0.value, isProtected: $0.isProtected)
            }
        }
        password = values.password
        url = source.url
        notes = values.notes
        totpSecret = values.totpSecret
        totpPeriod = source.totpPeriod
        totpDigits = source.totpDigits
        enableTOTP = source.hasTOTP
        favorite = source.favorite
        tags = source.tags
        newTagDraft = ""
        deletedFieldIDs = []
        revealedFieldIDs = []
    }

    private func save() {
        entry.title = title.trimmingCharacters(in: .whitespaces)
        entry.username = username
        // Seal only what changed, so untouched fields keep their ciphertext.
        if password != opened.password { entry.passwordSealed = passwordVM.seal(password) }
        entry.url = url
        if notes != opened.notes { entry.notesSealed = passwordVM.seal(notes) }
        let newTOTP = enableTOTP ? totpSecret.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !enableTOTP {
            entry.totpSecretSealed = nil
        } else if newTOTP != opened.totpSecret {
            entry.totpSecretSealed = passwordVM.seal(newTOTP)
        }
        entry.totpPeriod = totpPeriod
        entry.totpDigits = totpDigits
        entry.favorite = favorite
        entry.tags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Persist the entry first; the bridge replication for custom
        // fields ties them to the parent's row, so the parent must exist
        // before fields land.
        passwordVM.saveEntry(entry)

        // Flush custom field deletes against the model side, then upsert
        // remaining fields.
        for id in deletedFieldIDs {
            if let stale = entry.customFields.first(where: { $0.id == id }) {
                passwordVM.deleteCustomField(stale)
            }
        }
        for draft in customFields {
            if let existing = entry.customFields.first(where: { $0.id == draft.id }) {
                let before = opened.fields.first { $0.id == draft.id }
                guard before != draft else { continue } // untouched
                existing.key = draft.key
                if before?.value != draft.value { existing.sealedValue = passwordVM.seal(draft.value) ?? "" }
                existing.isProtected = draft.isProtected
                passwordVM.saveCustomField(existing)
            } else if !draft.key.isEmpty || !draft.value.isEmpty {
                // An untouched "Add Field" row is not a field.
                let field = CustomField(
                    id: draft.id,
                    entryId: entry.id,
                    key: draft.key,
                    sealedValue: passwordVM.seal(draft.value) ?? "",
                    isProtected: draft.isProtected
                )
                passwordVM.saveCustomField(field)
            }
        }

        onSaved?(entry.id)
        dismiss()
    }

    /// 20-char password matching the existing generator (≥1 lower,
    /// upper, digit, symbol; shuffled).
    static func generatePassword() -> String {
        let lower = "abcdefghijklmnopqrstuvwxyz"
        let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let digits = "0123456789"
        let symbols = "!@#$%^&*()_+-=[]{}|;:,.<>?"
        let all = lower + upper + digits + symbols

        var chars: [Character] = []
        chars.append(lower.randomElement()!)
        chars.append(upper.randomElement()!)
        chars.append(digits.randomElement()!)
        chars.append(symbols.randomElement()!)
        for _ in 0..<16 {
            chars.append(all.randomElement()!)
        }
        return String(chars.shuffled())
    }
}
