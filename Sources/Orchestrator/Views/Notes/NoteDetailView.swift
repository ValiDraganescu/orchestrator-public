import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Notes tab's content column: the selected note, or a hint.
struct NotesDetail: View {
    @ObservedObject private var library = NotesLibrary.shared

    var body: some View {
        if let id = library.selectedID, let summary = library.notes.first(where: { $0.id == id }) {
            NoteDetailView(summary: summary)
                .id(id)
                .overlay(alignment: .bottom) {
                    if let toast = library.toast {
                        ActionToast(text: toast)
                            .padding(.bottom, AppShellTokens.paddingXL)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: library.toast)
        } else {
            EmptyState(
                icon: "note.text",
                title: "No note selected",
                message: "Press ⇧⌥Space in any app and start talking — the note is written as you speak. Say \u{201C}screenshot 1\u{201D} or \u{201C}screenshot 2\u{201D} to put that monitor in the note. Press ⇧⌥Space again to finish."
            )
        }
    }
}

/// One note: title, metadata, then the paragraphs and screenshots in
/// order (each picture with its path on disk). Preview is the rendered
/// Markdown (`MarkdownPreview`); Edit is the raw `note.md`. While the note is being recorded
/// it shows the live document, the utterance in progress, and the latest
/// capture notice, and stays in Preview.
struct NoteDetailView: View {
    let summary: NoteStore.Summary

    @ObservedObject private var library = NotesLibrary.shared
    @ObservedObject private var notes = NoteTakingController.shared
    @Environment(\.screenIsShown) private var screenIsShown

    private enum Mode: Hashable { case preview, edit }

    @State private var mode: Mode = .preview
    @State private var loaded: NoteDocument?
    @State private var draft = ""
    @State private var saveWork: DispatchWorkItem?

    private var isRecording: Bool { notes.activeNoteID == summary.id }
    private var isTitling: Bool { library.titling.contains(summary.id) }
    private var document: NoteDocument? { isRecording ? (notes.liveDocument ?? loaded) : loaded }
    private var store: NoteStore { library.store }
    private var title: String {
        guard let t = document?.title, !t.isEmpty else { return summary.title }
        return t
    }

    var body: some View {
        // The header on the window's ground, the note on a content sheet.
        VStack(spacing: 0) {
            header
            Group {
                if mode == .edit, !isRecording {
                    editor
                } else {
                    preview
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentSheet()
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
        .task(id: library.revision) { load() }
        .onChange(of: isRecording) { _, recording in
            if recording { switchMode(.preview) }
        }
        .onDisappear {
            flushSave()
            if mode == .edit { library.generateTitle(for: summary.id, onlyIfUntitled: true) }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .scaledFont(.system(size: 20, weight: .semibold))
                    .textSelection(.enabled)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(summary.createdAt.formatted(date: .abbreviated, time: .shortened))
                    let shots = document?.imageCount ?? summary.imageCount
                    if shots > 0 {
                        Text("· \(shots) screenshot\(shots == 1 ? "" : "s")")
                    }
                    Text("·")
                    Text(summary.folder)
                        .scaledFont(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(summary.folder)
                }
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer(minLength: AppShellTokens.paddingL)
            if isTitling {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Naming\u{2026}")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .frame(height: 26)
                .help("Claude Haiku is titling this note from its text")
            }
            if isRecording {
                RecordingBadge(phase: notes.phase) { notes.stop() }
            }
            Picker("Mode", selection: Binding(get: { mode }, set: { switchMode($0) })) {
                Text("Preview").tag(Mode.preview)
                Text("Edit").tag(Mode.edit)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
            .disabled(isRecording)
            .help(isRecording ? "The note is being recorded — edit it when the session ends" : "Edit the note's Markdown")
            Menu {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.noteFile(for: summary.id))])
                }
                Button("Copy as Markdown  \u{21E7}\u{2318}C") {
                    flushSave()
                    library.copyMarkdown(summary.id)
                }
                .help("The note's Markdown with every picture linked by its full path, so it renders wherever you paste it")
                Button("Copy Folder Path") { copy(summary.folder) }
                Button("Open note.md") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: store.noteFile(for: summary.id)))
                }
                Button("Generate Title") {
                    switchMode(.preview)
                    library.generateTitle(for: summary.id, onlyIfUntitled: false)
                }
                .disabled(isRecording || isTitling)
                .help("Claude Haiku names the note from its text (never its pictures)")
                Divider()
                Button("Move to Trash", role: .destructive) { library.trash(summary.id) }
                    .disabled(isRecording)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, AppShellTokens.paddingXXL)
        .padding(.top, AppShellTokens.titleBarInsetHeight + AppShellTokens.paddingS)
        .padding(.bottom, AppShellTokens.paddingL)
    }

    // MARK: - Preview

    /// The note through the app's one Markdown renderer (the file viewer's `MarkdownPreview`):
    /// lists, tasks, headings, code, tables, links; each screenshot a figure loaded from the
    /// note's folder with its caption, path and Copy / Reveal / Open. While recording, the page
    /// stays at its end and the live tail sits under it.
    private var preview: some View {
        VStack(spacing: 0) {
            let blocks = document?.blocks ?? []
            if blocks.isEmpty, !isRecording {
                Text("This note is empty. Switch to Edit to type into it.")
                    .scaledFont(.system(size: 14))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .padding(AppShellTokens.paddingXXL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                MarkdownPreview(markdown: document?.previewMarkdown ?? "",
                                filePath: store.noteFile(for: summary.id),
                                imageActions: true, followsEnd: isRecording, pageStyle: Self.pageStyle)
            }
            if isRecording {
                liveTail
                    .padding(.horizontal, AppShellTokens.paddingXXL)
                    .padding(.vertical, AppShellTokens.paddingM)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The page on the sheet itself, its text as wide as the native note was.
    private static let pageStyle = """
        html, body { background: transparent; }
        body { padding: 24px 28px 40px; }
        #c { max-width: 860px; }
        #c > :first-child { margin-top: 0; }
        """

    /// What is being said right now, and the latest capture notice.
    private var liveTail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !notes.livePartial.isEmpty {
                Text(notes.livePartial)
                    .scaledFont(.system(size: 14))
                    .italic()
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if notes.phase == .recording {
                Label("Listening — pauses are fine. Say \u{201C}screenshot 1\u{201D} / \u{201C}screenshot 2\u{201D}; ⇧⌥Space ends the note.", systemImage: "waveform")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
            } else if notes.phase == .finishing {
                Label("Transcribing the last words\u{2026}", systemImage: "hourglass")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
            }
            if let notice = notes.notice, notice.isError {
                Label(notice.text, systemImage: "exclamationmark.triangle.fill")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Edit

    /// The editor exists only while the Notes tab is on screen. Its layer stays in the window
    /// (transparent) under every other sidebar tab, and AppKit picks a drop target by frame,
    /// ignoring SwiftUI's opacity and hit testing: a hidden `TextEditor` took the files dragged
    /// from Finder onto a Projects terminal and typed their paths into the note (2026-11-20).
    private var editor: some View {
        Group {
            if screenIsShown {
                TextEditor(text: $draft)
                    .scaledFont(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(AppShellTokens.paddingL)
            } else {
                Color.clear
            }
        }
        .onChange(of: draft) { _, _ in scheduleSave() }
    }

    private func switchMode(_ new: Mode) {
        guard new != mode else { return }
        if mode == .edit {
            flushSave()
            loaded = NoteDocument.parse(draft)
            library.generateTitle(for: summary.id, onlyIfUntitled: true)
        } else {
            draft = (try? String(contentsOfFile: store.noteFile(for: summary.id), encoding: .utf8)) ?? ""
        }
        mode = new
    }

    private func load() {
        guard mode == .edit else {
            loaded = try? store.load(summary.id)
            return
        }
        // A title Haiku wrote while the editor was open: take it into the
        // draft unless the user has typed one, or the next save drops it.
        guard let file = try? store.load(summary.id),
              !NoteStore.isDefaultTitle(file.title),
              NoteStore.isDefaultTitle(NoteDocument.parse(draft).title) else { return }
        draft = NoteDocument.replacingTitle(in: draft, with: file.title)
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { flushSave() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func flushSave() {
        guard let work = saveWork else { return }
        work.cancel()
        saveWork = nil
        guard mode == .edit else { return }
        do {
            try store.saveMarkdown(draft, id: summary.id)
            library.noteChanged(summary.id, rereadOpenNote: false)
        } catch {
            Log.info("Notes: save \(summary.id) failed: \(error)")
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// "● Recording · Stop" in the note header.
private struct RecordingBadge: View {
    let phase: NoteTakingController.Phase
    let stop: () -> Void
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .opacity(pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
            Text(phase == .finishing ? "Saving\u{2026}" : "Recording")
                .scaledFont(.system(size: 12, weight: .semibold))
            if phase == .recording {
                Button("Stop", action: stop)
                    .controlSize(.small)
                    .help("End the session (⇧⌥Space)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Color.red.opacity(0.15)))
    }
}
