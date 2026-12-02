import Combine
import Foundation

/// When a file last changed on disk, as far as the viewer can tell.
public struct FileStamp: Equatable, Sendable {
    public let modified: Date?
    public let size: Int

    public static func read(_ path: String) -> FileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return FileStamp(modified: attrs[.modificationDate] as? Date, size: (attrs[.size] as? Int) ?? 0)
    }
}

/// The file viewer's open file, kept in step with the disk both ways.
///
/// - **Autosave.** An edit is written 400ms after typing stops. Switching
///   files, closing the viewer or quitting flushes it at once (`flush`).
/// - **Changes from outside** (an agent editing the open file) are picked
///   up by `checkDisk`, which the viewer calls once a second:
///   - with no unsaved edits the text reloads in place (`reloadGeneration`;
///     the editor keeps its caret and scroll);
///   - with unsaved edits that differ from the new disk text it's a
///     `.conflict`: autosave stops until the user picks `reloadFromDisk`
///     (drop theirs) or `keepMine` (overwrite the disk);
///   - a deleted file is `.deleted`: autosave stops (it would bring the
///     file back) until the user saves it again or closes it.
/// - **Autosave never overwrites what it hasn't seen.** It writes only when
///   the disk still has the stamp of the last read or write; otherwise it
///   reconciles first.
///
/// - **Undo is the file's own.** `undoManager` holds this file's edits:
///   the editor types onto it and `replaceText` (a CSV cell, Format with the
///   editor hidden) registers there too. Opening another file or taking the
///   disk's text clears it, so ⌘Z never reaches past what's on screen.
///
/// Media files only track the stamp (`checkDisk` returns true when it
/// moved, so the preview reloads); their bytes stay with the preview.
@MainActor
public final class EditorDocument: ObservableObject {
    public enum DiskState: Equatable, Sendable {
        case inSync
        /// The disk changed under unsaved edits.
        case conflict
        case deleted
    }

    /// Files over this open read-only (Quick Look).
    public static let maxEditableBytes = 2_000_000

    /// The editor's text. Typing sets it; a change schedules a save.
    @Published public var text = "" {
        didSet { if text != oldValue { scheduleSave() } }
    }
    /// Bumped when another file is loaded: the editor starts at the top.
    @Published public private(set) var loadGeneration = 0
    /// Bumped when the same file is re-read from disk: the editor keeps
    /// its caret and scroll.
    @Published public private(set) var reloadGeneration = 0
    @Published public private(set) var path: String?
    @Published public private(set) var diskState: DiskState = .inSync
    @Published public private(set) var loadFailed = false
    @Published public private(set) var tooLarge = false
    @Published public private(set) var saveError: String?
    /// File size in bytes as last read (for the header).
    @Published public private(set) var byteCount = 0
    /// Bumped on every write to disk (the diff view reloads on it).
    @Published public private(set) var writeGeneration = 0

    /// The open file's undo stack (see the type's doc).
    public let undoManager = UndoManager()

    /// The text as last read from or written to disk.
    private var savedText = ""
    private var stamp: FileStamp?
    private var editable = false
    private var saveTask: Task<Void, Never>?
    let saveDelay: UInt64

    public init(saveDelayNanoseconds: UInt64 = 400_000_000) {
        saveDelay = saveDelayNanoseconds
    }

    public var hasUnsavedEdits: Bool { editable && text != savedText }

    /// Opens `path`, flushing the previous file's pending edit first.
    /// `editable` is false for media: only the stamp is tracked.
    public func open(_ path: String, editable: Bool) {
        flush()
        self.path = path
        self.editable = editable
        diskState = .inSync
        saveError = nil
        loadFailed = false
        tooLarge = false
        stamp = FileStamp.read(path)
        byteCount = stamp?.size ?? 0
        let loaded: String
        if !editable {
            loaded = ""
        } else if byteCount > Self.maxEditableBytes {
            tooLarge = true
            self.editable = false
            loaded = ""
        } else if let read = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) {
            loaded = read
        } else {
            loadFailed = true
            self.editable = false
            loaded = ""
        }
        savedText = loaded
        text = loaded
        undoManager.removeAllActions()
        loadGeneration += 1
    }

    /// Writes a pending edit now. Skipped while the disk disagrees
    /// (conflict, deleted, or changed since the last read).
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    /// Compares the disk with what was last read or written. Returns true
    /// when the file changed (media previews reload on it).
    @discardableResult
    public func checkDisk() -> Bool {
        guard let path else { return false }
        let now = FileStamp.read(path)
        guard now != stamp else { return false }
        stamp = now
        guard let now else {
            if editable { diskState = .deleted }
            return true
        }
        byteCount = now.size
        guard editable else { return true }
        guard now.size <= Self.maxEditableBytes,
              let disk = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else {
            // Grew past the cap or stopped being text: keep the buffer, but
            // don't autosave over it.
            diskState = .conflict
            return true
        }
        if disk == text {
            // Someone wrote what we have (or our edit raced theirs to the
            // same text).
            savedText = disk
            diskState = .inSync
        } else if disk == savedText {
            // Touched, content unchanged: unsaved edits are still safe.
            diskState = .inSync
        } else if text == savedText {
            savedText = disk
            text = disk
            diskState = .inSync
            undoManager.removeAllActions()
            reloadGeneration += 1
        } else {
            saveTask?.cancel()
            saveTask = nil
            diskState = .conflict
        }
        return true
    }

    /// Conflict or deleted: drop the unsaved edit and take the disk.
    public func reloadFromDisk() {
        guard let path else { return }
        let stillEditing = editable
        diskState = .inSync
        stamp = FileStamp.read(path)
        byteCount = stamp?.size ?? 0
        guard stillEditing, let disk = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else { return }
        savedText = disk
        text = disk
        undoManager.removeAllActions()
        reloadGeneration += 1
    }

    /// Replaces the whole text as one undoable step (`actionName` names it
    /// in Edit ▸ Undo). For changes made while no editor shows; an editor
    /// on screen applies them itself, onto the same stack.
    public func replaceText(_ new: String, actionName: String) {
        guard new != text else { return }
        let old = text
        text = new
        undoManager.registerUndo(withTarget: self) { document in
            document.replaceText(old, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    /// Conflict or deleted: write the buffer over whatever is on disk.
    public func keepMine() {
        guard let path, editable else { return }
        saveTask?.cancel()
        saveTask = nil
        write(text, to: path)
        if saveError == nil { diskState = .inSync }
    }

    // MARK: Saving

    private func scheduleSave() {
        guard hasUnsavedEdits, diskState == .inSync else { return }
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.saveTask = nil
            self?.save()
        }
    }

    private func save() {
        guard let path, hasUnsavedEdits, diskState == .inSync else { return }
        guard FileStamp.read(path) == stamp else {
            // Changed since we last looked: reconcile, don't overwrite.
            checkDisk()
            if diskState == .inSync, hasUnsavedEdits { write(text, to: path) }
            return
        }
        write(text, to: path)
    }

    private func write(_ value: String, to path: String) {
        do {
            try value.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
            savedText = value
            stamp = FileStamp.read(path)
            byteCount = stamp?.size ?? 0
            saveError = nil
            writeGeneration += 1
        } catch {
            saveError = "save failed: \(error.localizedDescription)"
        }
    }
}
