import SwiftUI
import UniformTypeIdentifiers

/// The entry screen's Attachments section on the phone: the same files as
/// on the Mac (they sync over the Phone link, sealed). Add Files picks any
/// number from Files; tapping a file decrypts it and asks where in Files to
/// save it; swipe to delete (confirmed).
struct EntryAttachmentsSection: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    let entry: PasswordEntry
    let notify: (String) -> Void

    @State private var showImporter = false
    @State private var isAdding = false
    @State private var exportDocument: AttachmentFileDocument?
    @State private var exportName = ""
    @State private var exportType: UTType = .data
    @State private var pendingDelete: PasswordAttachment?

    var body: some View {
        Section {
            ForEach(entry.attachments) { attachment in
                Button {
                    prepareExport(attachment)
                } label: {
                    HStack {
                        Image(systemName: Self.symbol(for: attachment))
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { pendingDelete = attachment } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            Button {
                showImporter = true
            } label: {
                HStack {
                    Label("Add Files", systemImage: "paperclip")
                    if isAdding {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isAdding)
        } header: {
            Text("Attachments")
        } footer: {
            Text("Encrypted in the vault and synced with your Mac. Tap a file to save it to Files.")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            isAdding = true
            Task {
                let failures = await vm.addAttachments(urls, to: entry)
                isAdding = false
                notify(failures.isEmpty
                       ? (urls.count == 1 ? "Attached \(urls[0].lastPathComponent)" : "Attached \(urls.count) files")
                       : "Couldn't attach " + failures.joined(separator: "; "))
            }
        }
        .fileExporter(
            isPresented: Binding(get: { exportDocument != nil }, set: { if !$0 { exportDocument = nil } }),
            document: exportDocument,
            contentType: exportType,
            defaultFilename: exportName
        ) { result in
            switch result {
            case .success: notify("Saved \(exportName)")
            case .failure(let error): notify("Couldn't save: \(error.localizedDescription)")
            }
            exportDocument = nil
        }
        .confirmationDialog(
            "Delete \(pendingDelete?.filename ?? "this file")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let pendingDelete { vm.deleteAttachment(pendingDelete) }
                pendingDelete = nil
            }
        } message: {
            Text("It's removed from the vault on this iPhone and on your Mac.")
        }
    }

    private func prepareExport(_ attachment: PasswordAttachment) {
        Task {
            do {
                let data = try await vm.attachmentData(attachment)
                exportName = attachment.filename
                exportType = UTType(mimeType: attachment.mimeType) ?? .data
                exportDocument = AttachmentFileDocument(data: data)
            } catch {
                notify("Couldn't open \(attachment.filename): \(error.localizedDescription)")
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

/// The decrypted bytes handed to `fileExporter`; lives only while the
/// save sheet is up.
struct AttachmentFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
