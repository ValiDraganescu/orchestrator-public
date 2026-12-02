import AppKit
import PDFKit
import SwiftUI
import OrchestratorCore
import OrchestratorSyntax
import OrchestratorUI
import OrchestratorPasswordManager

/// An entry's attachment, decrypted in memory and shown beside the entry
/// with the file viewer's renderers, picked by extension (`FileKind`): JSON
/// as a tree (Format / Minify), CSV as a table, Markdown rendered, SVG and
/// images drawn, PDFs in PDFKit, any other text highlighted in `CodeEditor`.
/// JSON, CSV, Markdown and SVG switch between the rendering and the source.
///
/// It opens **read-only**. Edit turns editing on (typing, CSV cells,
/// Format counts as a change); Save seals the new bytes into the vault
/// (`PasswordManagerViewModel.replaceAttachment`) and they sync. Turning
/// Edit off with unsaved changes asks first. Nothing is written to disk
/// unless the operator downloads it.
struct VaultAttachmentViewer: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    let attachment: PasswordAttachment
    let toast: (String) -> Void

    private enum Loaded {
        /// UTF-8 text (any kind that renders from text, or plain text).
        case text
        case image(NSImage)
        case pdf(PDFDocument)
        case unsupported(String)
        case failed(String)
    }

    /// Larger text stays read-only: the editor gets slow, as in the file viewer.
    private static let maxEditableBytes = 2 * 1024 * 1024

    @State private var loaded: Loaded?
    /// The text as decrypted from the vault.
    @State private var original = ""
    /// The text shown (formatted, edited).
    @State private var text = ""
    /// The text when Edit was turned on: what turning it off goes back to.
    @State private var editBase = ""
    @State private var documentVersion = 0
    @State private var edit: EditorEdit?
    @State private var isEditing = false
    @State private var showsSource = false
    @State private var isSaving = false
    @State private var confirmLeaveEdit = false
    @State private var info: String?
    @State private var undoManager = UndoManager()
    @StateObject private var zoom = PreviewZoom()
    @Environment(\.textScale) private var textScale

    private var kind: FileKind { FileKind.of(path: attachment.filename) }
    private var isText: Bool { if case .text = loaded { return true } else { return false } }
    private var hasRendering: Bool { isText && kind.hasViewModes }
    private var canEdit: Bool { isText && original.utf8.count <= Self.maxEditableBytes }
    private var hasChanges: Bool { text != original }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: attachment.id) { await load() }
        .alert("Keep your changes to \(attachment.filename)?", isPresented: $confirmLeaveEdit) {
            Button("Save") { save() }
            Button("Discard", role: .destructive) { discardEdits() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save writes them into the vault (and to your iPhone). Discard goes back to the file as it was.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Image(systemName: isEditing ? "pencil.circle.fill" : "lock.open.fill")
                .foregroundStyle(isEditing ? Color.orange : Color.green)
                .scaledFont(.system(size: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.filename)
                    .scaledFont(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detailsLine)
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            }
            .layoutPriority(-1)
            Spacer(minLength: AppShellTokens.paddingS)
            controls
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    private var detailsLine: String {
        var parts: [String] = []
        if let info, !showsSource, hasRendering { parts.append(info) } else {
            parts.append(MediaPreview.byteSize(isText ? text.utf8.count : attachment.size))
        }
        if isEditing {
            parts.append(hasChanges ? "edited, not saved" : "editing")
        } else {
            parts.append("read-only")
        }
        parts.append("in memory only")
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: AppShellTokens.paddingXS) {
            if hasRendering {
                Picker("View", selection: $showsSource) {
                    Text("Preview").tag(false)
                    Text(kind == .svg ? "Source" : "Text").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show the rendering or the text")
            }
            if isText, kind == .json {
                FormatJSONButton(format: { format(minify: false) }, minify: { format(minify: true) })
            }
            switch loaded {
            case .image, .pdf:
                PreviewZoomControls(zoom: zoom)
            default:
                EmptyView()
            }
            if canEdit {
                Toggle(isOn: Binding(get: { isEditing }, set: { setEditing($0) })) {
                    Label("Edit", systemImage: "pencil")
                }
                .toggleStyle(.button)
                .help(isEditing ? "Stop editing" : "Edit this file (it opens read-only)")
            }
            if isEditing, hasChanges {
                Button {
                    save()
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Save", systemImage: "checkmark")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(isSaving)
                .help("Save into the vault (\u{2318}S)")
            }
            if isText {
                IconButton(symbol: "doc.on.doc", help: "Copy the text (clears in 30s)", hitZone: 26) {
                    SecureClipboard.shared.copy(text)
                    toast("Copied \u{2014} clears in 30s")
                }
            }
            IconButton(symbol: "arrow.down.circle", help: "Download \(attachment.filename)\u{2026}", hitZone: 26) {
                download()
            }
            IconButton(symbol: "xmark", help: "Close the file", hitZone: 26) {
                close()
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch loaded {
        case nil:
            ProgressView().controlSize(.small)
        case .failed(let reason):
            EmptyState(icon: "exclamationmark.triangle", title: "Couldn't open \(attachment.filename)", message: reason)
        case .unsupported(let reason):
            EmptyState(icon: "doc.questionmark", title: "No preview for this kind of file", message: reason) {
                Button("Download\u{2026}") { download() }
            }
        case .image(let image):
            ImagePreview(image: image, zoom: zoom)
        case .pdf(let document):
            PDFPreview(document: document, zoom: zoom)
        case .text:
            if hasRendering, !showsSource {
                rendering
            } else {
                editor
            }
        }
    }

    @ViewBuilder
    private var rendering: some View {
        switch kind {
        case .json:
            JSONPreview(text: text, info: $info, showLine: { _ in showsSource = true }, undoManager: undoManager)
        case .csv:
            CSVPreview(text: text, path: attachment.filename, info: $info, showLine: { _ in showsSource = true },
                       undoManager: undoManager, isEditable: isEditing) { newText, _ in
                text = newText
            }
        case .markdown:
            MarkdownPreview(markdown: text)
        case .svg:
            if let image = NSImage(data: Data(text.utf8)), image.isValid {
                ImagePreview(image: image, zoom: zoom)
            } else {
                EmptyState(icon: "photo", title: "Couldn't draw this SVG", message: "Its source is under Source.")
            }
        default:
            editor
        }
    }

    private var editor: some View {
        CodeEditor(
            text: $text,
            language: SyntaxLanguage.detect(path: attachment.filename),
            documentVersion: documentVersion,
            fontSize: 12.5 * textScale,
            wrapsLines: true,
            edit: edit,
            undoManager: undoManager,
            isEditable: isEditing
        )
    }

    // MARK: - Actions

    private func setEditing(_ on: Bool) {
        if on {
            editBase = text
            isEditing = true
        } else if text != editBase {
            confirmLeaveEdit = true
        } else {
            isEditing = false
        }
    }

    private func discardEdits() {
        text = editBase
        documentVersion += 1
        undoManager.removeAllActions()
        isEditing = false
    }

    /// Read-only, it re-prints what's shown (nothing to save unless Edit is
    /// turned on); editing, it's one undoable change.
    private func format(minify: Bool) {
        switch minify ? JSONFormatter.minify(text) : JSONFormatter.format(text) {
        case .success(let output):
            guard output != text else { return }
            if isEditing, showsSource {
                edit = EditorEdit(text: output, actionName: minify ? "Minify JSON" : "Format JSON")
            } else {
                text = output
                documentVersion += 1
            }
        case .failure(.hasComments):
            toast("Not formatted: its comments would be lost")
        case .failure(.invalid(let error)):
            toast("Not valid JSON: \(error.description)")
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let data = Data(text.utf8)
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let saved = try await passwordVM.replaceAttachment(attachment, with: data)
                pwSelection.viewedAttachments[attachment.entryId] = saved.id
                toast("Saved \(attachment.filename) to the vault")
            } catch {
                toast("Couldn't save \(attachment.filename): \(error.localizedDescription)")
            }
        }
    }

    private func close() {
        if isEditing, text != editBase {
            confirmLeaveEdit = true
            return
        }
        pwSelection.viewedAttachments[attachment.entryId] = nil
    }

    private func download() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        panel.prompt = "Download"
        panel.message = isEditing && hasChanges
            ? "The file as shown, with your unsaved edits, is saved here."
            : "The file is decrypted and saved here."
        let shown: Data? = isText ? Data(text.utf8) : nil
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    if let shown {
                        try await Task.detached(priority: .userInitiated) { try shown.write(to: url, options: [.atomic]) }.value
                    } else {
                        try await passwordVM.exportAttachment(attachment, to: url)
                    }
                    toast("Saved \(url.lastPathComponent) to \(url.deletingLastPathComponent().lastPathComponent)")
                } catch {
                    toast("Couldn't save \(attachment.filename): \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Loading

    private func load() async {
        let data: Data
        do {
            data = try await passwordVM.attachmentData(attachment)
        } catch {
            loaded = .failed(error.localizedDescription)
            return
        }
        let kind = kind
        let result = await Task.detached(priority: .userInitiated) { () -> (Loaded, String?) in
            Self.decode(data, kind: kind)
        }.value
        guard !Task.isCancelled else { return }
        if let decoded = result.1 {
            original = decoded
            text = decoded
            documentVersion += 1
        }
        loaded = result.0
    }

    /// Pick the renderer from the extension, then the bytes.
    nonisolated private static func decode(_ data: Data, kind: FileKind) -> (Loaded, String?) {
        switch kind {
        case .pdf:
            if let document = PDFDocument(data: data) { return (.pdf(document), nil) }
        case .image:
            if let image = NSImage(data: data), image.isValid { return (.image(image), nil) }
        case .audio, .video:
            return (.unsupported("Audio and video play from a file: download it to play it."), nil)
        case .text, .markdown, .csv, .json, .svg:
            break
        }
        if let text = utf8Text(data) { return (.text, text) }
        if data.starts(with: Data("%PDF-".utf8)), let document = PDFDocument(data: data) { return (.pdf(document), nil) }
        if let image = NSImage(data: data), image.isValid { return (.image(image), nil) }
        return (.unsupported("It isn't text, an image or a PDF. Download it to open it in another app."), nil)
    }

    /// UTF-8 with no NULs in its first 8 KB.
    nonisolated private static func utf8Text(_ data: Data) -> String? {
        guard !data.prefix(8192).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
