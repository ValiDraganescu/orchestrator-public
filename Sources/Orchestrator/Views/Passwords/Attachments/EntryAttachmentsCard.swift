import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OrchestratorUI
import OrchestratorPasswordManager

/// The entry detail's Attachments card: any number of files, sealed in the
/// vault (`VaultDatabase+Attachments`). Add Files… (or drop files on the
/// card) attaches; View (or a double-click) opens the file read-only in
/// `VaultAttachmentViewer` beside the entry, decrypted in memory; Download
/// asks where to save and decrypts there; Delete asks first. Attachments sync with the paired iPhone over the Phone link.
struct EntryAttachmentsCard: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    let entry: PasswordEntry
    let toast: (String) -> Void

    @State private var isAdding = false
    @State private var isDropTargeted = false
    @State private var pendingDelete: PasswordAttachment?

    var body: some View {
        Card(title: "Attachments", accessory: AnyView(addButton)) {
            if entry.attachments.isEmpty {
                Text(isAdding ? "Encrypting…" : "No files. Add some, or drop them here.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppShellTokens.paddingL)
            } else {
                ForEach(entry.attachments) { attachment in
                    row(attachment)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall)
                .stroke(Color.accentColor, lineWidth: 2)
                .opacity(isDropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedURLs(providers)
            return true
        }
        .alert(
            "Delete \(pendingDelete?.filename ?? "this file")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Cancel", role: .cancel) { pendingDelete = nil }
            Button("Delete", role: .destructive) {
                if let pendingDelete {
                    if pwSelection.viewedAttachments[entry.id] == pendingDelete.id {
                        pwSelection.viewedAttachments[entry.id] = nil
                    }
                    passwordVM.deleteAttachment(pendingDelete)
                }
                pendingDelete = nil
            }
        } message: {
            Text("It's removed from the vault on this Mac and on your iPhone. Download it first if you still need it.")
        }
    }

    private var addButton: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            if isAdding {
                ProgressView().controlSize(.small)
            }
            Button {
                chooseFiles()
            } label: {
                Label("Add Files…", systemImage: "paperclip")
                    .scaledFont(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(isAdding)
        }
    }

    private func row(_ attachment: PasswordAttachment) -> some View {
        let viewing = pwSelection.viewedAttachments[entry.id] == attachment.id
        return KeyValueRow(
            icon: Self.symbol(for: attachment),
            label: ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file)
                + " \u{00B7} " + attachment.createdAt.formatted(date: .abbreviated, time: .shortened),
            value: attachment.filename
        ) {
            IconButton(symbol: viewing ? "eye.fill" : "eye",
                       help: viewing ? "Close \(attachment.filename)" : "View \(attachment.filename)", hitZone: 26) {
                toggleViewer(attachment)
            }
            IconButton(symbol: "arrow.down.circle", help: "Download \(attachment.filename)…", hitZone: 26) {
                download(attachment)
            }
            IconButton(symbol: "trash", help: "Delete \(attachment.filename)", hitZone: 26) {
                pendingDelete = attachment
            }
        }
        .background(viewing ? Color.accentColor.opacity(0.12) : Color.clear, in: Rectangle())
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { pwSelection.viewedAttachments[entry.id] = attachment.id }
    }

    private func toggleViewer(_ attachment: PasswordAttachment) {
        if pwSelection.viewedAttachments[entry.id] == attachment.id {
            pwSelection.viewedAttachments[entry.id] = nil
        } else {
            pwSelection.viewedAttachments[entry.id] = attachment.id
        }
    }

    // MARK: - Actions

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Files are encrypted into the vault."
        panel.begin { response in
            guard response == .OK else { return }
            attach(panel.urls)
        }
    }

    private func loadDroppedURLs(_ providers: [NSItemProvider]) {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            attach(urls)
        }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }

    private func attach(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isAdding = true
        Task { @MainActor in
            let failures = await passwordVM.addAttachments(urls, to: entry)
            isAdding = false
            let added = urls.count - failures.count
            if failures.isEmpty {
                toast(added == 1 ? "Attached \(urls[0].lastPathComponent)" : "Attached \(added) files")
            } else {
                toast("Couldn't attach " + failures.joined(separator: "; "))
            }
        }
    }

    private func download(_ attachment: PasswordAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        panel.prompt = "Download"
        panel.message = "The file is decrypted and saved here."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await passwordVM.exportAttachment(attachment, to: url)
                    toast("Saved \(url.lastPathComponent) to \(url.deletingLastPathComponent().lastPathComponent)")
                } catch {
                    toast("Couldn't save \(attachment.filename): \(error.localizedDescription)")
                }
            }
        }
    }

    private static func symbol(for attachment: PasswordAttachment) -> String {
        guard let type = UTType(mimeType: attachment.mimeType) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
