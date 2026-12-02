import Foundation

/// A document as `show` returns it: the file, and what links to it.
public struct KnowledgeShown: Sendable, Equatable {
    public struct Reference: Sendable, Equatable {
        public let slug: String
        public let title: String
    }

    public let document: KnowledgeDocument
    /// The file's text, front matter included, without trailing blank lines.
    public let text: String
    /// The documents that link to it, by slug.
    public let linkedFrom: [Reference]
}

/// What `new` wrote.
public struct KnowledgeCreation: Sendable, Equatable {
    public let file: URL
    /// Up to three existing documents whose text matches the new title: link them, or merge into one.
    public let closeMatches: [String]
}

/// A project's knowledge base: `<docs>/knowledge/<slug>.md`, one topic per document, linked
/// with ordinary relative links. `INDEX.md` is generated from the documents.
public struct KnowledgeBase: Sendable {
    public static let indexFile = "INDEX.md"

    public let docs: URL
    /// The folder as the index names it: `docs/knowledge`.
    public let folderLabel: String
    public var folder: URL { docs.appendingPathComponent("knowledge", isDirectory: true) }

    /// - `folderLabel`: how `INDEX.md` names the folder; default `<docs folder name>/knowledge`,
    ///   which is its path from the main checkout.
    public init(docs: URL, folderLabel: String? = nil) {
        self.docs = docs
        self.folderLabel = folderLabel ?? "\(docs.lastPathComponent)/knowledge"
    }

    // MARK: Slugs

    private static let slugPattern = Rx(#"\A[a-z0-9]+(-[a-z0-9]+)*\z"#)

    /// Kebab-case: `a-z`, `0-9` and single `-` between words.
    public static func isValidSlug(_ slug: String) -> Bool { slugPattern.test(slug) }

    // MARK: Load

    /// Every document (`INDEX.md` excluded), sorted by slug, with links both ways. A missing folder is empty.
    public func documents() -> [KnowledgeDocument] {
        let names = DocsText.names(in: folder).filter { $0.hasSuffix(".md") && $0 != Self.indexFile && !$0.hasPrefix(".") }
        let loaded: [KnowledgeDocument] = names.compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard let text = DocsText.read(url) else { return nil }
            var document = KnowledgeDocument.parse(slug: String(name.dropLast(3)), text: text)
            document.modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return document
        }
        return Self.linked(loaded)
    }

    /// The documents with `linksTo` and `linkedFrom` filled in from their links.
    public static func linked(_ documents: [KnowledgeDocument]) -> [KnowledgeDocument] {
        let slugs = Set(documents.map(\.slug))
        var out: [String: Set<String>] = [:], into: [String: Set<String>] = [:]
        for document in documents {
            for link in document.links {
                guard let target = document.target(of: link), target != document.slug, slugs.contains(target) else { continue }
                out[document.slug, default: []].insert(target)
                into[target, default: []].insert(document.slug)
            }
        }
        return documents.map { document in
            var copy = document
            copy.linksTo = (out[document.slug] ?? []).sorted()
            copy.linkedFrom = (into[document.slug] ?? []).sorted()
            return copy
        }
    }

    // MARK: Search, show

    /// Ranked search over the folder; see `KnowledgeBase.search(_:query:limit:)`.
    public func search(_ query: String, limit: Int = 10) -> [KnowledgeHit] {
        Self.search(documents(), query: query, limit: limit)
    }

    /// One document with what links to it; `slug` may carry `.md`. Nil when there is no such document.
    public func show(_ slug: String) -> KnowledgeShown? {
        let name = slug.hasSuffix(".md") ? String(slug.dropLast(3)) : slug
        let all = documents()
        guard let document = all.first(where: { $0.slug == name }),
              let text = DocsText.read(folder.appendingPathComponent(name + ".md")) else { return nil }
        let titles = Dictionary(all.map { ($0.slug, $0.title) }, uniquingKeysWith: { first, _ in first })
        var trimmed = Substring(text)
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        return KnowledgeShown(
            document: document, text: String(trimmed),
            linkedFrom: document.linkedFrom.map { slug in
                let title = titles[slug] ?? ""
                return .init(slug: slug, title: title.isEmpty ? slug : title)
            }
        )
    }

    // MARK: Write

    /// Writes `knowledge/<slug>.md` (front matter and title, no body yet) and rewrites the index.
    /// Throws when the slug isn't kebab-case, a field is empty, or the document exists.
    @discardableResult
    public func new(slug: String, title: String, summary: String, area: String) throws -> KnowledgeCreation {
        guard Self.isValidSlug(slug) else { throw DocsModelError.invalidSlug(slug) }
        // One line each: a line break would end the front matter value or the heading.
        let oneLine = { (value: String) in DocsText.trim(value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")) }
        let (title, summary, area) = (oneLine(title), oneLine(summary), oneLine(area).lowercased())
        for (name, value) in [("title", title), ("summary", summary), ("area", area)] where value.isEmpty {
            throw DocsModelError.missingField(name)
        }
        let file = folder.appendingPathComponent(slug + ".md")
        guard !DocsText.exists(file) else { throw DocsModelError.documentExists(slug) }
        let close = Self.search(documents(), query: title, limit: 3).map(\.slug)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(KnowledgeDocument.newText(title: title, summary: summary, area: area).utf8).write(to: file, options: .withoutOverwriting)
        try writeIndex()
        return KnowledgeCreation(file: file, closeMatches: close)
    }

    /// `INDEX.md` for the folder as it is now.
    public func renderIndex() -> String {
        Self.renderIndex(documents(), folder: folderLabel)
    }

    /// Rewrites `INDEX.md`; leaves the file alone when it is already current.
    public func writeIndex() throws {
        let index = renderIndex()
        let file = folder.appendingPathComponent(Self.indexFile)
        if DocsText.read(file) == index { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(index.utf8).write(to: file, options: .atomic)
    }

    /// Problems in the folder as it is now; see `KnowledgeBase.check(_:directory:folder:)`.
    public func check() -> KnowledgeCheck {
        Self.check(documents(), directory: folder, folder: folderLabel)
    }
}
