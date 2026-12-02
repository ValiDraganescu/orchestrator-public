import Foundation
import OrchestratorProjectDocs

/// The knowledge base as the page shows it, read in one go off the main actor.
///
/// Equal only to itself (one `load`): SwiftUI compares a view's stored properties on every
/// update, and comparing every document's body made the page freeze for seconds each time an
/// agent edited the knowledge base (stall of 2026-11-17).
struct KnowledgeSnapshot: Sendable, Equatable {
    struct Area: Sendable, Equatable, Identifiable {
        /// The `area` of its documents; "other" for the ones without one.
        let name: String
        /// By title.
        let slugs: [String]
        var id: String { name }
    }

    let documents: [KnowledgeDocument]
    /// What `KnowledgeBase.check` found: things to fix, then advice.
    let problems: [KnowledgeProblem]
    let warnings: [KnowledgeProblem]
    let areas: [Area]
    private let bySlug: [String: KnowledgeDocument]
    /// Problems per document (warnings aside), by slug.
    let problemCounts: [String: Int]
    /// The links of each document that lead nowhere, as written (`missing.md`), by slug.
    let brokenLinks: [String: [String]]

    private let identity = UUID()

    static func == (lhs: KnowledgeSnapshot, rhs: KnowledgeSnapshot) -> Bool { lhs.identity == rhs.identity }

    static let noArea = "other"
    init(documents: [KnowledgeDocument], problems: [KnowledgeProblem] = [], warnings: [KnowledgeProblem] = [],
         brokenLinks: [String: [String]] = [:]) {
        self.documents = documents
        self.problems = problems
        self.warnings = warnings
        self.brokenLinks = brokenLinks
        var bySlug: [String: KnowledgeDocument] = [:]
        var grouped: [String: [KnowledgeDocument]] = [:]
        for document in documents {
            if bySlug[document.slug] == nil { bySlug[document.slug] = document }
            grouped[Self.area(of: document), default: []].append(document)
        }
        self.bySlug = bySlug
        areas = grouped.keys.sorted().map { name in
            Area(name: name, slugs: (grouped[name] ?? [])
                .sorted { Self.label($0).localizedStandardCompare(Self.label($1)) == .orderedAscending }
                .map(\.slug))
        }
        var counts: [String: Int] = [:]
        for problem in problems where problem.file.hasSuffix(".md") {
            counts[String(problem.file.dropLast(3)), default: 0] += 1
        }
        problemCounts = counts
    }

    /// Reads the folder: the documents, what `check` says, and each document's dead links.
    static func load(docs: URL) -> KnowledgeSnapshot {
        let base = KnowledgeBase(docs: docs)
        let documents = base.documents()
        let check = KnowledgeBase.check(documents, directory: base.folder, folder: base.folderLabel)
        let slugs = Set(documents.map(\.slug))
        var broken: [String: [String]] = [:]
        for document in documents {
            let dead = document.links.filter { link in
                if let target = document.target(of: link) { return !slugs.contains(target) }
                let path = link.path.removingPercentEncoding ?? link.path
                return !FileManager.default.fileExists(atPath: base.folder.appendingPathComponent(path).standardizedFileURL.path)
            }.map(\.href)
            if !dead.isEmpty { broken[document.slug] = dead }
        }
        return KnowledgeSnapshot(documents: documents, problems: check.problems, warnings: check.warnings, brokenLinks: broken)
    }

    func document(_ slug: String) -> KnowledgeDocument? { bySlug[slug] }

    static func area(of document: KnowledgeDocument) -> String { document.area.isEmpty ? noArea : document.area }
    static func label(_ document: KnowledgeDocument) -> String { document.title.isEmpty ? document.slug : document.title }

    /// The document a finding is about; nil for `INDEX.md`.
    func slug(of problem: KnowledgeProblem) -> String? {
        guard problem.file.hasSuffix(".md") else { return nil }
        let slug = String(problem.file.dropLast(3))
        return bySlug[slug] == nil ? nil : slug
    }

    // MARK: The list

    /// One row of the side list.
    enum Row: Equatable, Identifiable {
        case area(name: String, count: Int, isOpen: Bool)
        case document(slug: String, title: String, problems: Int)
        case hit(slug: String, title: String, area: String, line: String)

        var id: String {
            switch self {
            case .area(let name, _, _): return "area:" + name
            case .document(let slug, _, _): return "doc:" + slug
            case .hit(let slug, _, _, _): return "hit:" + slug
            }
        }
    }

    /// The documents grouped by area as one flat list: each area, then its documents while open.
    func rows(collapsed: Set<String>) -> [Row] {
        var rows: [Row] = []
        for area in areas {
            let open = !collapsed.contains(area.name)
            rows.append(.area(name: area.name, count: area.slugs.count, isOpen: open))
            guard open else { continue }
            for slug in area.slugs {
                guard let document = bySlug[slug] else { continue }
                rows.append(.document(slug: slug, title: Self.label(document), problems: problemCounts[slug] ?? 0))
            }
        }
        return rows
    }

    /// The ranked results of a search, best first.
    func hits(_ query: String, limit: Int = 50) -> [Row] {
        KnowledgeBase.search(documents, query: query, limit: limit).map { hit in
            .hit(slug: hit.slug, title: hit.title.isEmpty ? hit.slug : hit.title,
                 area: hit.area.isEmpty ? Self.noArea : hit.area, line: hit.line.isEmpty ? hit.summary : hit.line)
        }
    }

    // MARK: The page

    /// What the document's page renders: its body, then a block that strikes its dead links
    /// through, hides the title (the header shows it) and lists the documents that link here.
    func pageMarkdown(of document: KnowledgeDocument) -> String {
        var css = ".md > h1:first-of-type { display: none; }"
        let dead = (brokenLinks[document.slug] ?? []).filter { !$0.contains("<") && !$0.contains("\n") }
        if !dead.isEmpty {
            let selectors = Set(dead).sorted().map { href in
                ".md a[href=\"\(href.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"]"
            }
            css += " \(selectors.joined(separator: ", ")) { text-decoration: line-through; color: var(--color-foreground-muted); pointer-events: none; }"
        }
        css += " .md .backlinks { margin-top: 2.4em; padding-top: 0.4em; border-top: 1px solid var(--color-border); }"
            + " .md .backlinks h2 { border: 0; font-size: 15px; margin-top: 0.8em; }"
        var html = "<div class=\"backlinks\"><style>\(css)</style><h2>Linked from</h2>"
        let sources = document.linkedFrom.compactMap { bySlug[$0] }
        if sources.isEmpty {
            html += "<p class=\"muted\">No other document links here yet.</p>"
        } else {
            html += "<ul>" + sources.map { source in
                "<li><a href=\"\(Self.escape(source.slug)).md\">\(Self.escape(Self.label(source)))</a> <span class=\"muted\">\(Self.inlineCode(Self.escape(source.summary)))</span></li>"
            }.joined() + "</ul>"
        }
        html += "</div>"
        return document.body + "\n\n" + html + "\n"
    }

    /// `code` spans of escaped text as `<code>`.
    private static func inlineCode(_ escaped: String) -> String {
        escaped.replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
