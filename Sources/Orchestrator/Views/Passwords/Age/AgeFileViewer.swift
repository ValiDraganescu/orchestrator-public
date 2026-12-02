import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import OrchestratorUI
import OrchestratorPasswordManager

/// A decrypted age file shown from memory: text, images and PDFs render
/// here; anything else offers Save Decrypted…. Nothing is written to disk
/// unless the operator saves it. Close (or locking the vault) drops it.
struct AgeFileViewer: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    let file: AgeOpenedFile
    let toast: (String) -> Void

    private enum Content {
        case text(String)
        case image(NSImage)
        case pdf(PDFDocument)
        case unsupported
    }

    @State private var content: Content?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            Group {
                switch content {
                case .text(let text):
                    AgeTextView(text: text)
                case .image(let image):
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                            .padding(AppShellTokens.paddingL)
                    }
                case .pdf(let document):
                    AgePDFView(document: document)
                case .unsupported:
                    EmptyState(
                        icon: "doc.questionmark",
                        title: "No preview for this kind of file",
                        message: "Save it decrypted to open it in another app."
                    )
                case nil:
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: file.id) { content = await Self.load(file) }
    }

    private var toolbar: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "lock.open.fill")
                .foregroundStyle(.green)
                .scaledFont(.system(size: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text(file.filename).scaledFont(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file)) \u{00B7} opened with \(file.openedWith) \u{00B7} in memory only")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: AppShellTokens.paddingS)
            if case .text(let text) = content {
                Button {
                    SecureClipboard.shared.copy(text)
                    toast("Copied \u{2014} clears in 30s")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            Button {
                save()
            } label: {
                Label("Save Decrypted\u{2026}", systemImage: "square.and.arrow.down")
            }
            Button {
                passwordVM.closeAgeFile()
            } label: {
                Label("Close", systemImage: "xmark")
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .help("Close the file (⇧⌘W): its decrypted bytes are dropped")
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.filename
        panel.directoryURL = file.source.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        panel.message = "The decrypted file is written here."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await passwordVM.saveAgeOpenFile(to: url)
                    toast("Saved \(url.lastPathComponent)")
                } catch {
                    toast("Couldn't save: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Pick the renderer from the name and the bytes, off the main thread.
    private static func load(_ file: AgeOpenedFile) async -> Content {
        let data = file.data
        let ext = (file.filename as NSString).pathExtension
        return await Task.detached(priority: .userInitiated) { () -> Content in
            let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
            if type?.conforms(to: .pdf) == true || data.starts(with: Data("%PDF-".utf8)),
               let document = PDFDocument(data: data) {
                return .pdf(document)
            }
            if type?.conforms(to: .image) == true || type == nil, let image = NSImage(data: data), image.isValid {
                return .image(image)
            }
            if let text = textIfText(data, type: type) { return .text(text) }
            return .unsupported
        }.value
    }

    /// UTF-8 text with no NULs in its first 8 KB (any extension: config
    /// files, keys, .env often have none or an unknown one).
    nonisolated private static func textIfText(_ data: Data, type: UTType?) -> String? {
        if let type, type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .archive) {
            return nil
        }
        guard !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

/// Read-only, selectable text in an AppKit text view (fast for big files).
private struct AgeTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }
}

private struct AgePDFView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
