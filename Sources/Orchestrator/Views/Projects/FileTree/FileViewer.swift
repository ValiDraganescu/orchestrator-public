import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorSyntax
import OrchestratorUI

/// File viewer/editor for the Projects content pane: the left side of
/// `FilesTerminalSplit`, with the terminal on the right.
///
/// Text opens in `CodeEditor`, soft-wrapped or not per file type; Markdown,
/// SVG, CSV (a table) and JSON (a tree, plus Format) in Editor only /
/// Editor and Preview / Preview only (remembered per kind,
/// `EditorViewPreferences`); images, PDFs, video and audio in a
/// preview (`Preview/`); anything else that isn't UTF-8 text, or is too
/// large to edit, in Quick Look. Previews reload when the file changes on
/// disk. A text file with changes since the last commit can show them
/// instead, as a unified diff (`Diff/`, the header's Changes toggle).
/// ⌘F finds in whichever pane shows text: the editor, the table, the tree,
/// the Markdown page, the PDF, the diff (`OrchestratorSyntax/Find/`).
///
///   ┌──────────────────────────────────────────────┐
///   │ AppState.swift                  [⌕] [×]      │
///   │ 1  import Foundation                         │
///   └──────────────────────────────────────────────┘
struct FileViewer: View {
    let path: String
    /// Esc closes the file only while the terminal is folded away: next to
    /// a visible terminal, Esc belongs to it (Claude's interrupt, vim).
    var closesOnEscape = false
    /// Where to put the caret (Search Everywhere); applied once this file
    /// is loaded.
    var jump: EditorJump? = nil
    /// The file's diff instead of the editor (the tree's `diffPath`: a file
    /// opened from the Changes list starts there).
    var showsChanges: Binding<Bool> = .constant(false)
    /// ⌘-click / ⌘B code navigation (the tree's checkout); nil = off.
    var navigation: CodeNavigationContext? = nil
    /// The checkout's code intelligence behind completion; nil = the
    /// file's own words.
    var intelligence: EditorIntelligence? = nil
    /// Close the file (clears the tree's selection).
    let onDismiss: () -> Void

    /// The open file's text, autosave and disk sync (`EditorDocument`).
    @StateObject private var document = EditorDocument()
    @Environment(\.textScale) private var textScale

    /// Soft wrap per file type and the view mode per kind, remembered.
    @ObservedObject private var prefs = EditorViewPreferences.shared
    /// A Search Everywhere line hit in a preview shows the
    /// text beside it for this file only, without changing the kind's mode.
    @State private var modeOverride: FileViewMode?
    /// Bumped when the file changes on disk (previews reload on it).
    @State private var diskVersion = 0
    /// The preview's details line ("1920 × 1080 · 245 KB").
    @State private var info: String?
    @StateObject private var zoom = PreviewZoom()
    /// The editor's top line, for the side-by-side Markdown preview.
    @State private var scrollSync = PreviewScrollSync()
    /// The file's changes since the last commit (`Diff/`).
    @StateObject private var changes = FileDiffModel()
    /// Shared with every diff in the app (`DiffViewControls`).
    @AppStorage(DiffStyle.wholeFileKey) private var wholeFileDiff = false
    /// A double-click in the diff, a CSV row or a JSON value: the editor
    /// opens on that line.
    @State private var viewerJump: EditorJump?
    /// Format / Minify JSON while the editor shows: one undoable edit.
    @State private var editorEdit: EditorEdit?
    /// Why Format couldn't run (invalid JSON, comments).
    @State private var formatError: String?
    /// Lines dragged over in the diff.
    @State private var diffSelection: DiffSelection?
    /// The find bar: its query and options outlive the bar, the pane and
    /// the file.
    @StateObject private var find = FindSession()

    var body: some View {
        viewer
            .background(AppShellTokens.contentBackground, in: Rectangle())
        .onAppear { openFile() }
        .onChange(of: path) { _, _ in
            // Another file: `open` flushes the previous one's pending edit.
            find.reset()
            modeOverride = nil
            info = nil
            formatError = nil
            zoom.reset()
            openFile()
        }
        // Leaving (another project or checkout, closing) or quitting
        // writes a pending edit now, not 400ms later.
        .onDisappear { document.flush() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            document.flush()
        }
        // A line hit in Markdown or SVG needs the text: show it beside
        // the preview.
        .onChange(of: jump?.id, initial: true) { _, _ in
            if let jump, jump.path == path, jump.line != nil, hasModes, prefs.mode(for: kind) == .preview { modeOverride = .split }
            // A line hit lands in the editor, not the diff.
            if let jump, jump.path == path, jump.line != nil, jump.isFresh, showsChanges.wrappedValue { showsChanges.wrappedValue = false }
        }
        // Saved, reloaded, or changed on disk: the diff follows.
        .onChange(of: document.writeGeneration) { _, _ in changes.reload() }
        .onChange(of: document.reloadGeneration) { _, _ in changes.reload() }
        .onChange(of: diskVersion) { _, _ in changes.reload() }
        .onChange(of: wholeFileDiff, initial: true) { _, whole in changes.wholeFile = whole }
        .onChange(of: document.text) { _, _ in formatError = nil }
        .focusedSceneValue(\.fileViewer, menuActions)
        // The bar's pane went away (another view mode, the diff toggled).
        .onChange(of: findPanes) { _, panes in
            if let pane = find.pane, !panes.contains(pane) { find.dismiss(ifIn: pane) }
        }
        .task(id: path) { await watchDisk() }
        .task(id: showingDiff) { await pollDiff() }
        .background {
            FindKeyCatcher(session: find, defaultPane: { defaultFindPane })
                .frame(width: 0, height: 0)
            // Esc closes the file — `keyboardShortcut` on an invisible
            // Button is the project-standard way to bind escape. While the
            // find bar is open, Esc closes the bar first.
            if closesOnEscape, !find.isOpen {
                Button("", action: dismiss)
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
            }
        }
    }

    private func dismiss() {
        onDismiss()
    }

    @ViewBuilder
    private var viewer: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if document.diskState != .inSync {
                DiskStateBanner(
                    state: document.diskState,
                    reload: document.reloadFromDisk,
                    keepMine: document.keepMine,
                    close: dismiss
                )
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            let icon = FileTreeModel.icon(forName: filename, isDirectory: false)
            Image(systemName: icon.symbol)
                .scaledFont(.system(size: 14))
                .foregroundStyle(icon.color)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(filename)
                    .scaledFont(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(relativePath)
                    .scaledFont(.system(size: 10, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let info = headerInfo {
                Text(info)
                    .scaledFont(.system(size: 11).monospacedDigit())
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
            }
            if let formatError {
                Text(formatError)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(Color.red.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let saveError = document.saveError {
                Text(saveError)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(Color.red.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if showsZoom {
                PreviewZoomControls(zoom: zoom)
            }
            if canShowChanges, changes.diff != nil || showingDiff {
                ChangesToggle(isOn: showingDiff, added: changes.diff?.added ?? 0, removed: changes.diff?.removed ?? 0, toggle: toggleChanges)
            }
            if showingDiff {
                DiffViewControls()
            }
            if showsEditor || showingDiff {
                SoftWrapToggle(isOn: wraps, typeLabel: EditorViewPreferences.fileTypeLabel(for: path), toggle: toggleWrap)
            }
            if canFormat {
                FormatJSONButton(format: { format(minify: false) }, minify: { format(minify: true) })
            }
            if hasModes {
                ViewModeGroup(mode: mode, textName: textName, select: setMode)
            }
            if isPreviewing || kind == .csv {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .scaledFont(.system(size: 11))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open in Default App")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Image(systemName: "folder")
                    .scaledFont(.system(size: 11))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(closesOnEscape ? "Close (Esc)" : "Close")
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(AppShellTokens.dividerOverlay, in: Rectangle())
    }

    @ViewBuilder
    private var content: some View {
        if showingDiff {
            diffView
        } else if kind.isMedia, kind != .svg {
            MediaPreview(path: path, kind: kind, version: diskVersion, find: kind == .pdf ? find : nil, zoom: zoom, info: $info)
                .id(path)
                .findBar(kind == .pdf ? find : nil, pane: .rendered)
        } else if showsQuickLook {
            QuickLookPreview(url: URL(fileURLWithPath: path), version: diskVersion)
        } else if kind.hasViewModes {
            switch mode {
            case .editor:
                editorView
            case .split:
                EditorPreviewSplit(prefs: prefs) {
                    editorView
                } preview: {
                    renderedView(live: true)
                }
            case .preview:
                renderedView(live: false)
            }
        } else {
            editorView
        }
    }

    /// Markdown rendered, SVG drawn, CSV as a table, JSON as a tree. Beside
    /// the editor (`live`) it shows the text as typed and, for Markdown and
    /// CSV, follows the editor's scroll.
    private func renderedView(live: Bool) -> some View {
        rendering(live: live)
            .findBar(kind == .svg ? nil : find, pane: .rendered)
    }

    @ViewBuilder
    private func rendering(live: Bool) -> some View {
        switch kind {
        case .markdown:
            MarkdownPreview(markdown: document.text, sync: live ? scrollSync : nil, find: find, filePath: path, openFile: navigation.map { nav in { nav.openFile($0) } })
        case .csv:
            CSVPreview(text: document.text, path: path, sync: live ? scrollSync : nil, find: find, info: $info, showLine: openInEditor(line:),
                       undoManager: document.undoManager, onEdit: { replaceText($0, actionName: $1) })
                .id(path)
        case .json:
            JSONPreview(text: document.text, find: find, info: $info, showLine: openInEditor(line:), undoManager: document.undoManager)
                .id(path)
        default:
            MediaPreview(path: path, kind: kind, version: diskVersion, liveText: live && !document.text.isEmpty ? document.text : nil, zoom: zoom, info: $info)
                .id(path)
        }
    }

    /// Tree-sitter highlighted editor with line numbers
    /// (`OrchestratorSyntax`); files it has no grammar for show plain.
    private var editorView: some View {
        CodeEditor(
            text: $document.text,
            // The loaded document's path, not `path`: on a switch the new
            // path renders a beat before its text loads.
            language: language,
            documentVersion: document.loadGeneration,
            reloadVersion: document.reloadGeneration,
            fontSize: 13 * textScale,
            wrapsLines: wraps,
            jump: editorJump,
            edit: editorEdit,
            onTopLineChange: (kind == .markdown || kind == .csv) && mode == .split ? { [scrollSync] line in scrollSync.send(line) } : nil,
            find: find,
            navigation: navigation,
            filePath: document.path,
            undoManager: document.undoManager,
            intelligence: intelligence
        )
        .findBar(find, pane: .text)
    }

    // MARK: Changes

    /// Text files: anything the editor can show (SVG's source too).
    private var canShowChanges: Bool {
        (!kind.isMedia || kind == .svg) && !showsQuickLook
    }

    private var showingDiff: Bool {
        showsChanges.wrappedValue && canShowChanges
    }

    private func toggleChanges() {
        showsChanges.wrappedValue = !showingDiff
        if showingDiff { changes.reload() }
    }

    @ViewBuilder
    private var diffView: some View {
        if let layout = changes.layout {
            DiffView(
                layout: layout,
                wraps: wraps,
                fontSize: 12.5,
                selection: $diffSelection,
                // A file opens a few rows above its first change.
                scrollTarget: layout.firstChangeRow.map { (AnyHashable(path), max(0, $0 - 3), UnitPoint.top) },
                find: find,
                onDoubleClick: { row in layout.headLine(atRow: row).map(openInEditor(line:)) },
                selectionActions: { selection in
                    if let range = selection.headRange(in: layout) {
                        Button("Open in Editor") { openInEditor(line: range.lowerBound) }
                            .buttonStyle(.borderedProminent)
                    }
                })
            .id(path)
            .findBar(find, pane: .diff)
        } else {
            VStack(spacing: AppShellTokens.paddingM) {
                if changes.loaded {
                    Image(systemName: "checkmark.circle")
                        .scaledFont(.system(size: 22))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Text("No changes since the last commit")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Button("Show the File") { showsChanges.wrappedValue = false }
                        .controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Double-click in the diff (or a CSV row, a JSON value): the editor,
    /// on that line, beside the preview when only the preview shows.
    private func openInEditor(line: Int) {
        viewerJump = EditorJump(path: path, line: line)
        showsChanges.wrappedValue = false
        if hasModes, mode == .preview { modeOverride = .split }
    }

    /// The newer of a Search Everywhere hit and a jump from inside the viewer.
    private var editorJump: EditorJump? {
        let candidates = [jump, viewerJump].compactMap { $0 }.filter { $0.path == document.path }
        return candidates.max { $0.issuedAt < $1.issuedAt }
    }

    /// While the diff shows, a commit or a stage elsewhere changes it too.
    private func pollDiff() async {
        guard showingDiff else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            changes.reload()
        }
    }

    // MARK: Find

    /// The panes on screen that ⌘F can search, left to right.
    private var findPanes: [FindSession.Pane] {
        if showingDiff { return [.diff] }
        if showsQuickLook { return [] }
        if kind == .pdf { return [.rendered] }
        if kind.isMedia, kind != .svg { return [] }
        guard kind.hasViewModes else { return [.text] }
        let rendered: [FindSession.Pane] = kind == .svg ? [] : [.rendered]
        switch mode {
        case .editor: return [.text]
        case .split: return [.text] + rendered
        case .preview: return rendered
        }
    }

    /// ⌘F with the focus outside every pane (the file tree, nothing): the
    /// pane last searched while it's on screen, else the rendering.
    private var defaultFindPane: FindSession.Pane? {
        let panes = findPanes
        if let last = find.lastPane, panes.contains(last) { return last }
        return panes.last
    }

    // MARK: Wrap and modes

    private var language: SyntaxLanguage? {
        document.path.flatMap(SyntaxLanguage.detect(path:))
    }

    private var wraps: Bool {
        let detected = SyntaxLanguage.detect(path: path)
        return prefs.wraps(path: path, isCode: detected != nil && detected != .markdown)
    }

    private func toggleWrap() {
        prefs.setWraps(!wraps, path: path)
    }

    /// Markdown, SVG, CSV and JSON whose text could load: the three view
    /// modes.
    private var hasModes: Bool {
        kind.hasViewModes && !document.tooLarge && !document.loadFailed
    }

    private var mode: FileViewMode {
        guard hasModes else { return .preview }
        return modeOverride ?? prefs.mode(for: kind)
    }

    private func setMode(_ mode: FileViewMode) {
        guard hasModes else { return }
        showsChanges.wrappedValue = false
        modeOverride = nil
        prefs.setMode(mode, for: kind)
    }

    private var textName: String {
        kind == .svg ? "Source" : "Editor"
    }

    /// The editor is on screen (wrap applies to it).
    private var showsEditor: Bool {
        if showsQuickLook { return false }
        if kind.hasViewModes { return mode != .preview }
        return !kind.isMedia
    }

    private var menuActions: FileViewerActions {
        FileViewerActions(
            canWrap: showsEditor || showingDiff,
            wraps: wraps,
            toggleWrap: toggleWrap,
            hasModes: hasModes,
            mode: mode,
            textName: textName,
            setMode: setMode,
            canFormat: canFormat,
            format: { format(minify: false) },
            minify: { format(minify: true) },
            hasChanges: canShowChanges && (changes.diff != nil || showingDiff),
            showsChanges: showingDiff,
            toggleChanges: toggleChanges
        )
    }

    // MARK: Disk

    private func openFile() {
        document.open(path, editable: !kind.isMedia || kind == .svg)
        if !kind.isMedia || kind == .svg { changes.open(path) }
    }

    /// Polls the file once a second while it's open. Text the user hasn't
    /// edited reloads in place; under unsaved edits it's a conflict (the
    /// banner). Previews reload on `diskVersion`.
    private func watchDisk() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, document.path == path else { continue }
            if document.checkDisk() { diskVersion += 1 }
        }
    }

    private var headerInfo: String? {
        if document.tooLarge {
            return MediaPreview.byteSize(document.byteCount) + " · read-only, too large to edit"
        }
        if showsQuickLook { return MediaPreview.byteSize(document.byteCount) }
        if kind == .csv || kind == .json { return hasModes && mode != .editor ? info : nil }
        return isPreviewing ? info : nil
    }

    /// A change made outside the editor (Format, a CSV cell): through the
    /// editor while it shows, so it's one undo step there and the editor
    /// doesn't keep stale text; otherwise into the document. Either way it's
    /// one step on the file's undo stack, and autosaves.
    private func replaceText(_ text: String, actionName: String) {
        if showsEditor, !showingDiff {
            editorEdit = EditorEdit(text: text, actionName: actionName)
        } else {
            document.replaceText(text, actionName: actionName)
        }
    }

    // MARK: Format

    /// JSON whose text loaded.
    private var canFormat: Bool {
        kind == .json && hasModes
    }

    /// Re-prints the JSON off the main actor (2-space indent, or no
    /// whitespace), keeping key order and every value's exact text. In the
    /// editor it's one undoable edit; otherwise the text changes directly.
    private func format(minify: Bool) {
        guard canFormat else { return }
        let text = document.text
        let path = path
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                minify ? JSONFormatter.minify(text) : JSONFormatter.format(text)
            }.value
            guard document.path == path, document.text == text else { return }
            switch result {
            case .success(let formatted):
                guard formatted != text else { return }
                replaceText(formatted, actionName: minify ? "Minify JSON" : "Format JSON")
            case .failure(.hasComments):
                formatError = "Has comments: formatting would drop them"
            case .failure(.invalid(let error)):
                formatError = "Can't format: \(error)"
            }
        }
    }

    // MARK: Classification

    private var kind: FileKind {
        FileKind.of(path: path)
    }

    private var filename: String {
        (path as NSString).lastPathComponent
    }

    private var relativePath: String {
        path
    }

    /// Text that couldn't go in the editor.
    private var showsQuickLook: Bool {
        !kind.isMedia && (document.tooLarge || document.loadFailed)
    }

    /// A media preview (or Quick Look) is showing.
    private var isPreviewing: Bool {
        (kind.isMedia && !(kind == .svg && mode == .editor)) || showsQuickLook
    }

    private var showsZoom: Bool {
        switch kind {
        case .image, .pdf: return true
        case .svg: return mode != .editor
        default: return false
        }
    }
}

/// Under the header when the open file and the disk disagree. Autosave
/// is paused until one of the buttons settles it.
private struct DiskStateBanner: View {
    let state: EditorDocument.DiskState
    let reload: () -> Void
    let keepMine: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(.system(size: 12))
                .foregroundStyle(.orange)
            Text(message)
                .scaledFont(.system(size: 11))
                .lineLimit(2)
            Spacer()
            if state == .conflict {
                Button("Reload from Disk", action: reload)
                Button("Keep My Version", action: keepMine)
            } else {
                Button("Save Again", action: keepMine)
                Button("Close", action: close)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(Color.orange.opacity(0.12), in: Rectangle())
    }

    private var message: String {
        state == .conflict
            ? "The file changed on disk while you had unsaved edits. Autosave is paused."
            : "The file was deleted on disk. Autosave is paused."
    }
}

