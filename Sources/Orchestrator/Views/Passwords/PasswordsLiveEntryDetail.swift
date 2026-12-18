import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPasswordManager

/// Entry detail view backed by a real `PasswordEntry`. Replaces
/// the mock-driven `PasswordEntryDetailView` for the live path. Uses
/// the DesignLab cards/chrome but wires copy, TOTP, edit, delete to the
/// actual vault.
///
/// Secret fields are sealed on the entry and decrypted only while shown:
/// the password and hidden custom fields when the eye is on (and for a
/// copy), notes behind Show, plain custom fields while their row is on
/// screen, the TOTP secret once per code. `revealed` holds the ciphertexts
/// the user unmasked (keyed by ciphertext, so an edit re-masks); leaving
/// the entry clears it.
struct PasswordsLiveEntryDetail: View {
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    let entry: PasswordEntry

    /// Ciphertexts the user unmasked (password, hidden fields, notes).
    @State private var revealed: Set<String> = []
    @State private var showDeleteConfirm = false

    /// Derived domain + accent used by `DomainBadge`. We adapt-once so
    /// the badge has the same color stability across the list/detail
    /// (the adapter hashes the domain).
    private var adapted: MockPasswordEntry { PasswordsAdapter.make(entry) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXXL) {
                header
                credentialsCard
                if entry.hasTOTP {
                    Card(title: "One-time code") {
                        TOTPLiveView(
                            generate: { [passwordVM, entry] in passwordVM.totpCode(for: entry) },
                            period: entry.totpPeriod,
                            digits: entry.totpDigits
                        ) { code in
                            SecureClipboard.shared.copy(code)
                            passwordVM.markUsed(entry)
                            toast("Copied TOTP \u{2014} clears in 30s")
                        }
                        .padding(AppShellTokens.paddingL)
                    }
                }
                if !entry.customFields.isEmpty {
                    Card(title: "Custom fields") {
                        ForEach(entry.customFields) { field in
                            customFieldRow(field)
                        }
                    }
                }
                EntryAttachmentsCard(entry: entry, toast: toast)
                metadataCard
                if let sealedNotes = entry.notesSealed, !sealedNotes.isEmpty {
                    notesCard(sealedNotes)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onChange(of: entry.id) { _, _ in revealed = [] }
        .onDisappear { revealed = [] }
        .alert("Delete this entry?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                passwordVM.deleteEntry(entry)
                pwSelection.selectedEntryID = nil
            }
        } message: {
            Text("\(entry.title.isEmpty ? "Untitled" : entry.title) will be removed from the vault. This can't be undone here.")
        }
        // Escape dismisses the Entry detail, mirroring the back button.
        // No-op when nothing is selected; an open sheet swallows Escape
        // before it reaches here (AppKit modal behavior).
        .onExitCommand {
            if pwSelection.selectedEntryID != nil {
                pwSelection.selectedEntryID = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            FilledIconButton(symbol: "chevron.left", help: "Back") {
                pwSelection.selectedEntryID = nil
            }
            DomainBadge(domain: adapted.domain, color: adapted.accent, size: 44)
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(entry.title.isEmpty ? "Untitled" : entry.title)
                        .scaledFont(.title2).bold()
                        .textSelection(.enabled)
                    Button {
                        passwordVM.toggleFavorite(entry)
                    } label: {
                        Image(systemName: entry.favorite ? "star.fill" : "star")
                            .scaledFont(.system(size: 16))
                            .foregroundStyle(entry.favorite ? Color.yellow : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(entry.favorite ? "Remove from favorites" : "Mark as favorite")
                }
                Text(entry.url)
                    .scaledFont(.callout.monospaced())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .textSelection(.enabled)
                if !entry.tags.isEmpty {
                    HStack(spacing: AppShellTokens.paddingXS) {
                        ForEach(entry.tags, id: \.self) { tag in
                            Chip(label: tag, color: chipColor(for: tag), icon: nil)
                        }
                    }
                }
                VaultSharedProjectChips(entryID: entry.id)
            }
            Spacer()
            HStack(spacing: AppShellTokens.paddingS) {
                VaultProjectShareMenu(entryID: entry.id)
                FilledIconButton(symbol: "pencil", help: "Edit") {
                    pwSelection.entryEditTarget = EntryEditTarget(
                        id: entry.id,
                        entry: entry,
                        isNew: false
                    )
                }
                FilledIconButton(symbol: "plus.square.on.square", help: "Duplicate") {
                    // A new entry, saved only from the sheet: Cancel leaves nothing behind.
                    let copy = PasswordEntry(kind: entry.kind, icon: entry.icon)
                    pwSelection.entryEditTarget = EntryEditTarget(
                        id: copy.id, entry: copy, isNew: true, duplicateOf: entry)
                }
                FilledIconButton(symbol: "trash", help: "Delete", tint: .red) {
                    showDeleteConfirm = true
                }
            }
        }
    }

    /// Stable color per tag name; matches PasswordsSidebar so a tag
    /// chip in the detail and its sidebar row read the same hue.
    private func chipColor(for tag: String) -> Color {
        var hash: UInt32 = 5381
        for byte in tag.utf8 {
            hash = (hash &* 33) &+ UInt32(byte)
        }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.55, brightness: 0.75)
    }

    private var credentialsCard: some View {
        Card(title: "Credentials") {
            credentialRow(
                label: "Username",
                value: entry.username,
                icon: "at",
                onCopy: entry.username.isEmpty ? nil : {
                    // Usernames are non-sensitive; persistent copy.
                    SecureClipboard.shared.copyPersistent(entry.username)
                    passwordVM.markUsed(entry)
                    toast("Copied username")
                }
            )
            passwordRow
            if !entry.url.isEmpty {
                credentialRow(
                    label: "URL",
                    value: entry.url,
                    icon: "link",
                    onCopy: {
                        SecureClipboard.shared.copyPersistent(entry.url)
                        passwordVM.markUsed(entry)
                        toast("Copied URL")
                    },
                    extraTrailing: AnyView(
                        IconButton(symbol: "arrow.up.right", help: "Open URL", hitZone: 26) {
                            if let url = URL(string: entry.url) {
                                NSWorkspace.shared.open(url)
                                passwordVM.markUsed(entry)
                            }
                        }
                    ),
                    monospaced: true
                )
            }
        }
    }

    private var passwordRow: some View {
        let sealed = entry.passwordSealed ?? ""
        let shown = !sealed.isEmpty && revealed.contains(sealed)
        return credentialRow(
            label: "Password",
            value: sealed.isEmpty ? "" : (shown ? passwordVM.reveal(sealed) : Self.mask),
            icon: "key",
            onCopy: sealed.isEmpty ? nil : {
                SecureClipboard.shared.copy(passwordVM.reveal(sealed))
                passwordVM.markUsed(entry)
                toast("Copied password \u{2014} clears in 30s")
            },
            extraTrailing: sealed.isEmpty ? nil : AnyView(
                IconButton(
                    symbol: shown ? "eye.slash" : "eye",
                    help: shown ? "Hide password" : "Show password",
                    hitZone: 26
                ) { toggle(sealed) }
            ),
            monospaced: true
        )
    }

    private func notesCard(_ sealed: String) -> some View {
        let shown = revealed.contains(sealed)
        return Card(
            title: "Notes",
            accessory: AnyView(
                Button(shown ? "Hide" : "Show") { toggle(sealed) }
                    .buttonStyle(.borderless)
                    .scaledFont(.caption)
            )
        ) {
            Group {
                if shown {
                    Text(passwordVM.reveal(sealed))
                        .textSelection(.enabled)
                } else {
                    Text("Hidden. Show to read them.")
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            .scaledFont(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppShellTokens.paddingL)
        }
    }

    private static let mask = String(repeating: "\u{2022}", count: 12)

    private func toggle(_ sealed: String) {
        if revealed.contains(sealed) { revealed.remove(sealed) } else { revealed.insert(sealed) }
    }

    private var metadataCard: some View {
        Card(title: "Metadata") {
            metadataRow(label: "Modified", value: entry.modifiedAt.formatted(date: .abbreviated, time: .shortened))
            metadataRow(label: "Created", value: entry.createdAt.formatted(date: .abbreviated, time: .shortened))
            if let used = entry.lastUsedAt {
                metadataRow(label: "Last used", value: used.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private func credentialRow(
        label: String,
        value: String,
        icon: String,
        onCopy: (() -> Void)?,
        extraTrailing: AnyView? = nil,
        monospaced: Bool = false
    ) -> some View {
        KeyValueRow(
            icon: icon,
            label: label,
            value: value.isEmpty ? "\u{2014}" : value,
            valueFont: .system(size: 13, design: monospaced ? .monospaced : .default)
        ) {
            if let extraTrailing { extraTrailing }
            if let onCopy {
                IconButton(symbol: "doc.on.doc", help: "Copy \(label)", hitZone: 26, action: onCopy)
            }
        }
    }

    private func customFieldRow(_ field: CustomField) -> some View {
        let name = field.key.isEmpty ? "(unnamed)" : field.key
        let sealed = field.sealedValue
        let shown = !field.isProtected || revealed.contains(sealed)
        // A plain field's value is on screen, so it's decrypted while its
        // row is; a hidden one only while unmasked.
        let value = sealed.isEmpty ? "\u{2014}" : (shown ? passwordVM.reveal(sealed) : Self.mask)
        return KeyValueRow(
            icon: field.isProtected ? "key" : "tag",
            label: name,
            value: value,
            valueFont: .system(size: 13, design: .monospaced)
        ) {
            if field.isProtected && !sealed.isEmpty {
                IconButton(
                    symbol: shown ? "eye.slash" : "eye",
                    help: shown ? "Hide \(name)" : "Show \(name)",
                    hitZone: 26
                ) { toggle(sealed) }
            }
            if !sealed.isEmpty {
                IconButton(symbol: "doc.on.doc", help: "Copy \(name)", hitZone: 26) {
                    SecureClipboard.shared.copy(passwordVM.reveal(sealed))
                    passwordVM.markUsed(entry)
                    toast("Copied \(field.key.isEmpty ? "value" : field.key) \u{2014} clears in 30s")
                }
            }
        }
    }

    private func metadataRow(label: String, value: String) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Text(label)
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 100, alignment: .leading)
            Text(value)
                .scaledFont(.system(size: 12, design: .monospaced))
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }

    private func toast(_ message: String) {
        pwSelection.passwordToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                if pwSelection.passwordToast == message { pwSelection.passwordToast = nil }
            }
        }
    }
}

/// Live TOTP display: regenerates the 6-digit code every second, draws
/// the countdown ring, and exposes a copy button. Pure read-only.
struct TOTPLiveView: View {
    /// Computes the current code, decrypting the secret for that one call.
    let generate: () -> String?
    let period: Int
    let digits: Int
    let onCopy: (String) -> Void

    @State private var code: String = ""
    @State private var progress: Double = 0
    @State private var secondsRemaining: Int = 30

    var body: some View {
        HStack(alignment: .center, spacing: AppShellTokens.paddingL) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: progress)
                Text("\(secondsRemaining)")
                    .scaledFont(.caption.monospacedDigit())
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text("TOTP")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(formattedCode)
                    .scaledFont(.title3.monospacedDigit())
                    .textSelection(.enabled)
            }

            Spacer()

            Button {
                onCopy(code)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.glass)
            .disabled(code.isEmpty)
        }
        .onAppear { tick() }
        .task { await tickLoop() }
    }

    private var formattedCode: String {
        guard code.count == digits else { return code }
        let mid = code.index(code.startIndex, offsetBy: digits / 2)
        return "\(code[..<mid]) \(code[mid...])"
    }

    private func tickLoop() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func tick() {
        code = generate() ?? ""
        secondsRemaining = TOTPGenerator.secondsRemaining(period: period)
        progress = TOTPGenerator.progress(period: period)
    }
}
