import AppKit
import OrchestratorCore
import SwiftUI

/// The Notes tab's list: every note under `NoteStore.root`, newest first,
/// plus the selection. The directory is the source of truth — reloaded on
/// tab activation and after every change the app makes.
@MainActor
final class NotesLibrary: ObservableObject {
    static let shared = NotesLibrary()

    /// Settable only so a render check can point the tab at a fixture folder.
    var store = NoteStore()

    @Published private(set) var notes: [NoteStore.Summary] = []
    @Published var selectedID: String?
    @Published var search = ""
    /// Bumped whenever the app rewrites a note file, so an open detail
    /// view re-reads it.
    @Published private(set) var revision = 0
    /// Notes Haiku is naming right now.
    @Published private(set) var titling: Set<String> = []
    /// Short confirmation shown over the note ("Copied … as Markdown").
    @Published private(set) var toast: String?
    private var toastWork: DispatchWorkItem?

    private init() {}

    var filtered: [NoteStore.Summary] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return notes }
        return notes.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.preview.localizedCaseInsensitiveContains(q) }
    }

    /// Bumped by every change the app makes, so a scan that started
    /// before it (and may miss a just-created note) is thrown away.
    private var generation = 0

    /// Rescan the notes folder off the main thread.
    func reload() {
        let store = store
        let started = generation
        Task.detached(priority: .userInitiated) {
            let list = store.list()
            await MainActor.run {
                NotesLibrary.shared.apply(list, scannedAt: started)
            }
        }
    }

    private func apply(_ list: [NoteStore.Summary], scannedAt started: Int) {
        guard started == generation else {
            reload()
            return
        }
        if list != notes { notes = list }
        if let id = selectedID, !list.contains(where: { $0.id == id }) { selectedID = nil }
        if selectedID == nil { selectedID = list.first?.id }
    }

    /// Re-read one note's summary after the app changed it.
    /// `rereadOpenNote` false = the change came from the open editor,
    /// which already shows it.
    func noteChanged(_ id: String, rereadOpenNote: Bool = true) {
        if rereadOpenNote { revision += 1 }
        generation += 1
        guard let summary = store.summary(for: id) else {
            notes.removeAll { $0.id == id }
            return
        }
        if let i = notes.firstIndex(where: { $0.id == id }) {
            notes[i] = summary
        } else {
            notes.insert(summary, at: 0)
            notes.sort { $0.createdAt > $1.createdAt }
        }
    }

    /// A blank note to type into.
    func createNote() {
        do {
            let id = try store.create(at: Date())
            noteChanged(id)
            selectedID = id
        } catch {
            Log.info("Notes: create failed: \(error)")
            NSSound.beep()
        }
    }

    /// Name a note with Claude Haiku from its text (`NoteTitler` — never
    /// its pictures). `onlyIfUntitled`: the automatic path, which leaves a
    /// note alone once it has a real title, also when one was typed while
    /// Haiku was thinking. Only the title line of `note.md` is rewritten.
    func generateTitle(for id: String, onlyIfUntitled: Bool) {
        guard !titling.contains(id), let doc = try? store.load(id) else { return }
        if onlyIfUntitled, !NoteStore.isDefaultTitle(doc.title) { return }
        guard NoteTitler.input(for: doc) != nil else { return }
        titling.insert(id)
        Task {
            let title = await NoteTitler.generate(for: doc)
            titling.remove(id)
            guard let title else { return }
            let file = store.noteFile(for: id)
            guard let current = try? String(contentsOfFile: file, encoding: .utf8) else { return }
            if onlyIfUntitled, !NoteStore.isDefaultTitle(NoteDocument.parse(current).title) { return }
            do {
                try store.saveMarkdown(NoteDocument.replacingTitle(in: current, with: title), id: id)
                Log.info("Notes: titled \(id) → \(title)")
                noteChanged(id)
            } catch {
                Log.info("Notes: saving the title of \(id) failed: \(error)")
            }
        }
    }

    /// Put the note's Markdown on the clipboard with every picture linked
    /// by its absolute path, so it still renders pasted anywhere else.
    func copyMarkdown(_ id: String) {
        guard let markdown = try? String(contentsOfFile: store.noteFile(for: id), encoding: .utf8) else {
            NSSound.beep()
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(NoteDocument.portableMarkdown(markdown, folder: store.folder(for: id)), forType: .string)
        let title = notes.first { $0.id == id }?.title ?? "note"
        showToast("Copied \u{201C}\(title)\u{201D} as Markdown")
    }

    /// ⇧⌘C: the selected note.
    func copySelectedMarkdown() {
        guard let id = selectedID else {
            NSSound.beep()
            return
        }
        copyMarkdown(id)
    }

    private func showToast(_ text: String) {
        toastWork?.cancel()
        toast = text
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    func trash(_ id: String) {
        do {
            try store.trash(id)
            generation += 1
        } catch {
            Log.info("Notes: trash \(id) failed: \(error)")
            NSSound.beep()
            return
        }
        let index = notes.firstIndex { $0.id == id }
        notes.removeAll { $0.id == id }
        if selectedID == id, let index {
            selectedID = notes.indices.contains(index) ? notes[index].id : notes.last?.id
        }
    }

    func revealRoot() {
        try? FileManager.default.createDirectory(atPath: store.root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.root)])
    }
}
