import Foundation
import OrchestratorShared

/// Notes on disk: one folder per note under the notes root, holding
/// `note.md` and the note's screenshots.
///
///     <App Support>/<AppName>/notes/
///       2026-10-02-143200/
///         note.md
///         screenshot-2-143205.png
///
/// Folder names sort chronologically and double as the note's id. No
/// index file: the list is a directory scan, so notes added, edited or
/// deleted outside the app (Finder, an agent) just show up.
public struct NoteStore: Sendable {
    public static let noteFileName = "note.md"

    public let root: String

    public init(root: String = NoteStore.defaultRoot()) {
        self.root = root
    }

    /// `~/Library/Application Support/<AppName>/notes/`.
    public static func defaultRoot() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("notes", isDirectory: true)
            .path
    }

    public struct Summary: Identifiable, Equatable, Sendable {
        /// Folder name.
        public let id: String
        public let folder: String
        public let title: String
        public let createdAt: Date
        public let modifiedAt: Date
        /// First paragraph, shortened.
        public let preview: String
        public let imageCount: Int
    }

    // MARK: - Paths

    public func folder(for id: String) -> String {
        (root as NSString).appendingPathComponent(id)
    }

    public func noteFile(for id: String) -> String {
        (folder(for: id) as NSString).appendingPathComponent(Self.noteFileName)
    }

    // MARK: - Reading

    /// Every note, newest first.
    public func list() -> [Summary] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        return names.compactMap { summary(for: $0) }.sorted { $0.createdAt > $1.createdAt }
    }

    public func summary(for id: String) -> Summary? {
        let file = noteFile(for: id)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file),
              let markdown = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        let doc = NoteDocument.parse(markdown)
        let modified = attrs[.modificationDate] as? Date ?? .distantPast
        let created = Self.date(fromFolderName: id) ?? (attrs[.creationDate] as? Date) ?? modified
        let preview = (doc.firstText ?? "").replacingOccurrences(of: "\n", with: " ")
        return Summary(
            id: id,
            folder: folder(for: id),
            title: doc.title.isEmpty ? id : doc.title,
            createdAt: created,
            modifiedAt: modified,
            preview: String(preview.prefix(160)),
            imageCount: doc.imageCount
        )
    }

    public func load(_ id: String) throws -> NoteDocument {
        NoteDocument.parse(try String(contentsOfFile: noteFile(for: id), encoding: .utf8))
    }

    // MARK: - Writing

    /// Make a new, empty note folder for `date` and write its `note.md`.
    /// Returns the note's id.
    @discardableResult
    public func create(at date: Date, title: String? = nil) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        let base = Self.folderName(for: date)
        var id = base
        var n = 2
        while fm.fileExists(atPath: folder(for: id)) {
            id = "\(base)-\(n)"
            n += 1
        }
        try fm.createDirectory(atPath: folder(for: id), withIntermediateDirectories: false)
        try save(NoteDocument(title: title ?? Self.defaultTitle(for: date)), id: id)
        return id
    }

    public func save(_ doc: NoteDocument, id: String) throws {
        try doc.markdown(folder: folder(for: id)).write(toFile: noteFile(for: id), atomically: true, encoding: .utf8)
    }

    /// Raw Markdown edit from the note editor.
    public func saveMarkdown(_ markdown: String, id: String) throws {
        try markdown.write(toFile: noteFile(for: id), atomically: true, encoding: .utf8)
    }

    /// Move the note's folder (text and screenshots) to the Trash.
    public func trash(_ id: String) throws {
        try FileManager.default.trashItem(at: URL(fileURLWithPath: folder(for: id)), resultingItemURL: nil)
    }

    /// A screenshot file name not yet used in the note's folder nor in
    /// `taken` (names handed out for captures still being written):
    /// `screenshot-<monitor>-<HHmmss>.png` (`screenshot-<HHmmss>.png` for
    /// the pointer's display).
    public func screenshotFileName(id: String, monitor: Int?, at date: Date, taken: Set<String> = []) -> String {
        let stamp = Self.formatter("HHmmss").string(from: date)
        let base = monitor.map { "screenshot-\($0)-\(stamp)" } ?? "screenshot-\(stamp)"
        var name = base + ".png"
        var n = 2
        while taken.contains(name) || FileManager.default.fileExists(atPath: (folder(for: id) as NSString).appendingPathComponent(name)) {
            name = "\(base)-\(n).png"
            n += 1
        }
        return name
    }

    // MARK: - Names

    public static func folderName(for date: Date) -> String {
        formatter("yyyy-MM-dd-HHmmss").string(from: date)
    }

    public static func date(fromFolderName name: String) -> Date? {
        formatter("yyyy-MM-dd-HHmmss").date(from: String(name.prefix(17)))
    }

    public static func defaultTitle(for date: Date) -> String {
        defaultTitlePrefix + formatter("EEE d MMM yyyy, HH:mm").string(from: date)
    }

    private static let defaultTitlePrefix = "Note — "

    /// Still the date placeholder (or no title at all) — nobody, human or
    /// `NoteTitler`, has named it yet.
    public static func isDefaultTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix(defaultTitlePrefix)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
}
