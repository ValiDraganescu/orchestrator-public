import Foundation

/// One artifact as the list shows it: `<docs>/artifacts/<slug>/` with its `artifact.json`.
public struct ArtifactSummary: Equatable, Sendable, Identifiable {
    public var id: String { slug }
    public let slug: String
    public let title: String
    public let summary: String
    public let folder: URL
    /// Whether the folder has the page (`index.html`).
    public let hasPage: Bool
    /// The newest modification of a file in the folder (not `shots/`).
    public let modified: Date
}

/// The project's artifacts: small web apps an agent writes into the docs folder, each with its
/// own SQLite database kept by the app (`ArtifactDataStore`). One folder per artifact:
///
/// ```
/// artifacts/<slug>/
///   artifact.json      { "title": "…", "summary": "…", "pages"?: [{ "path": "#/orders", "title": "Orders" }] }
///   index.html         the page (any other .html / .js / .css / image beside it is served too;
///                      every .html is a page of the viewer's address bar, `ArtifactPages`)
///   queries.json       the named queries the page runs: { "name": { "sql": "…", "write": false } }
///   migrations/*.sql   the schema, applied in file-name order, each once
/// ```
///
/// The files live in the docs folder (one copy for every checkout and worktree, committed by the
/// app); the data does not (`ArtifactDataStore.databaseURL`).
public struct ArtifactCatalog: Sendable {
    public static let folderName = "artifacts"
    public static let manifestFile = "artifact.json"
    public static let pageFile = "index.html"
    public static let queriesFile = "queries.json"
    public static let migrationsFolder = "migrations"
    /// Pictures taken with `docs_page_shot` (git-ignored like a feature's `shots/`); never a reason
    /// to reload the page.
    public static let shotsFolder = "shots"

    public let docs: URL
    public var folder: URL { docs.appendingPathComponent(Self.folderName, isDirectory: true) }

    public init(docs: URL) {
        self.docs = docs
    }

    /// kebab-case, 1…64 characters, starting with a letter or digit.
    public static func isValidSlug(_ slug: String) -> Bool {
        guard (1...64).contains(slug.count), let first = slug.unicodeScalars.first,
              CharacterSet.lowercaseLetters.contains(first) || CharacterSet.decimalDigits.contains(first) else { return false }
        return slug.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public func folder(of slug: String) -> URL { folder.appendingPathComponent(slug, isDirectory: true) }

    /// Every artifact, by title.
    public func list() -> [ArtifactSummary] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter(Self.isValidSlug).compactMap { slug -> ArtifactSummary? in
            let dir = folder(of: slug)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return summary(slug: slug, folder: dir)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public func summary(of slug: String) -> ArtifactSummary? {
        guard Self.isValidSlug(slug) else { return nil }
        let dir = folder(of: slug)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return summary(slug: slug, folder: dir)
    }

    private func summary(slug: String, folder dir: URL) -> ArtifactSummary {
        let manifest = Self.manifest(in: dir)
        let title = manifest["title"].flatMap { $0.isEmpty ? nil : $0 } ?? Self.sentence(slug)
        return ArtifactSummary(slug: slug, title: title, summary: manifest["summary"] ?? "", folder: dir,
                               hasPage: FileManager.default.fileExists(atPath: dir.appendingPathComponent(Self.pageFile).path),
                               modified: Self.fingerprint(of: dir).modified)
    }

    /// The artifact's folder; throws when there is none.
    public func existingFolder(of slug: String) throws -> URL {
        guard Self.isValidSlug(slug) else { throw ArtifactError.badSlug(slug) }
        let dir = folder(of: slug)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            let known = list().map(\.slug)
            throw ArtifactError.noSuchArtifact(slug, known: known)
        }
        return dir
    }

    /// Makes `artifacts/<slug>/` from the starter files. Never overwrites: a file already there is kept.
    public func create(slug: String, title: String?, summary: String?) throws -> (folder: URL, written: [String], kept: [String]) {
        guard Self.isValidSlug(slug) else { throw ArtifactError.badSlug(slug) }
        let dir = folder(of: slug)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent(Self.migrationsFolder), withIntermediateDirectories: true)
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? Self.sentence(slug)
        var written: [String] = [], kept: [String] = []
        for (name, text) in ArtifactTemplate.files(title: title, summary: summary ?? "") {
            let file = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: file.path) {
                kept.append(name)
                continue
            }
            try Data(text.utf8).write(to: file, options: .atomic)
            written.append(name)
        }
        return (dir, written, kept)
    }

    // MARK: - Files

    /// `artifact.json`'s string fields; empty when it is missing or not an object.
    static func manifest(in dir: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(manifestFile)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { $0 as? String }
    }

    /// What changes when a file of the artifact changes (names, sizes, dates; `shots/` and hidden
    /// files left out): the page reloads when it moves. Reads the disk: off main.
    public static func fingerprint(of dir: URL) -> (key: String, modified: Date) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
                                         options: [.skipsHiddenFiles]) else { return ("", .distantPast) }
        var parts: [String] = []
        var newest = Date.distantPast
        for case let url as URL in walker {
            let relative = String(url.path.dropFirst(dir.path.count + 1))
            if relative == shotsFolder || relative.hasPrefix(shotsFolder + "/") {
                walker.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]),
                  values.isDirectory != true else { continue }
            let date = values.contentModificationDate ?? .distantPast
            newest = max(newest, date)
            parts.append("\(relative)|\(values.fileSize ?? 0)|\(date.timeIntervalSinceReferenceDate)")
        }
        return (parts.sorted().joined(separator: "\n"), newest)
    }

    static func sentence(_ slug: String) -> String {
        let words = slug.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// Why an artifact command was refused.
public enum ArtifactError: LocalizedError, Equatable {
    case badSlug(String)
    case noSuchArtifact(String, known: [String])
    case noSuchQuery(String, known: [String])
    case badQueries(String)
    case migrationFailed(file: String, message: String)
    case sql(String)
    case badArgument(String)

    public var errorDescription: String? {
        switch self {
        case .badSlug(let slug):
            return "`slug` must be kebab-case (a-z, 0-9, -), at most 64 characters: \(slug)"
        case .noSuchArtifact(let slug, let known):
            return "no artifact \(slug)" + (known.isEmpty ? " (there are none yet: artifact_create makes one)" : " (there are: \(known.joined(separator: ", ")))")
        case .noSuchQuery(let name, let known):
            return "no query named \(name) in \(ArtifactCatalog.queriesFile)" + (known.isEmpty ? " (it has none)" : " (it has: \(known.joined(separator: ", ")))")
        case .badQueries(let why):
            return "\(ArtifactCatalog.queriesFile) can't be read: \(why)"
        case .migrationFailed(let file, let message):
            return "migration \(file) failed and was rolled back: \(message). Fix the file; it runs again on the next call."
        case .sql(let message):
            return message
        case .badArgument(let why):
            return why
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
