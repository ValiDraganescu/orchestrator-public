import Foundation

/// A relative link in a knowledge document.
public struct KnowledgeLink: Sendable, Equatable {
    /// As written: `other-doc.md#heading`.
    public let href: String
    /// The part before `#`; empty for a link to a heading of the same document.
    public let path: String
    /// The heading id after `#`, lower case; empty when the link has none.
    public let anchor: String
}

/// One document of the knowledge base: `knowledge/<slug>.md`.
///
///     ---
///     summary: One sentence: the question this document answers.
///     area: deploy
///     ---
///     # Title
public struct KnowledgeDocument: Sendable, Equatable, Identifiable {
    /// The file name without `.md`.
    public let slug: String
    /// The first `# ` heading, without Markdown marks; empty when there is none.
    public let title: String
    /// `summary` in the front matter.
    public let summary: String
    /// `area` in the front matter, lower case.
    public let area: String
    public let hasFrontMatter: Bool
    /// The id of every heading, in order (`## D4: Retries` → `d4`, `## Two words` → `two-words`).
    public let headings: [String]
    /// Relative links outside code; external and absolute ones are left out.
    public let links: [KnowledgeLink]
    /// The text below the front matter.
    public let body: String
    /// When the file changed last; nil for a document parsed from text.
    public var modified: Date?
    /// Slugs of the documents this one links to, sorted, each once. Filled by `KnowledgeBase`.
    public var linksTo: [String] = []
    /// Slugs of the documents that link to this one, sorted, each once. Filled by `KnowledgeBase`.
    public var linkedFrom: [String] = []

    public var id: String { slug }

    /// The document a link points at, when it stays in the folder: `x.md`, `./x.md`, or
    /// `#anchor` (this document). Nil for a link to any other file.
    public func target(of link: KnowledgeLink) -> String? {
        if link.path.isEmpty { return slug }
        guard let name = Self.documentPath.first(link.path)?[1] else { return nil }
        return name.removingPercentEncoding ?? name
    }

    // MARK: Parsing

    private static let documentPath = Rx(#"^(?:\./)?([^/]+)\.md$"#)
    private static let front = Rx(#"\A---\r?\n([\s\S]*?)\r?\n---\r?\n?"#)
    private static let keyValue = Rx(#"^([A-Za-z][\w-]*):\s*(.*)$"#)
    // Code blocks and inline code hold examples, not links or headings.
    private static let fenced = Rx(#"^(```|~~~)[^\n]*\n[\s\S]*?^\1[^\n]*$"#, .anchorsMatchLines)
    private static let inlineCode = Rx(#"`[^`\n]*`"#)
    private static let titleLine = Rx(#"^#\s+\S"#)
    private static let titleMark = Rx(#"^#\s+"#)
    private static let headingLine = Rx(#"^#{1,6}\s+\S"#)
    private static let headingMark = Rx(#"^#+\s+"#)
    private static let link = Rx(#"(?<!!)\[[^\]]*\]\(<?([^)\s>]+)>?(?:\s+"[^"]*")?\)"#)
    private static let external = Rx(#"^([a-z][a-z0-9+.-]*:|//|/)"#, .caseInsensitive)

    /// The id of every heading, as the rendered page gives it (`DocsMarkdownPage` calls the same
    /// `DocsText.headingID` on the heading's text). A heading keeps its inline code: `## The
    /// \`serve\` key` is `#the-serve-key` on the page, so it is here.
    static func headingIDs(unfenced: String) -> [String] {
        DocsText.lines(unfenced).filter(headingLine.test).map { DocsText.headingID(headingMark.replace($0, with: "")) }
    }

    /// One document, parsed from its text.
    public static func parse(slug: String, text: String) -> KnowledgeDocument {
        let clean = DocsText.withoutBOM(text)
        var meta: [String: String] = [:]
        var body = text
        var hasFront = false
        if let match = front.first(clean) {
            hasFront = true
            body = (clean as NSString).substring(from: match.range.length)
            for line in DocsText.lines(match[1] ?? "") {
                guard let pair = keyValue.first(line), let key = pair[1] else { continue }
                meta[key] = DocsText.unquote(DocsText.trim(pair[2] ?? ""))
            }
        }
        let unfenced = fenced.replace(body, with: "")
        let prose = inlineCode.replace(unfenced, with: "")
        let lines = DocsText.lines(prose)
        let title = lines.first(where: titleLine.test).map { DocsText.trim(titleMark.replace($0, with: "")) } ?? ""
        let headings = Self.headingIDs(unfenced: unfenced)
        var links: [KnowledgeLink] = []
        for match in link.all(prose) {
            guard let href = match[1], !external.test(href) else { continue }
            let parts = href.components(separatedBy: "#")
            let anchor = parts.count > 1 ? parts[1] : ""
            links.append(KnowledgeLink(href: href, path: parts[0], anchor: (anchor.removingPercentEncoding ?? anchor).lowercased()))
        }
        // A substring of an NSString stays bridged: comparing two of them goes character by
        // character through Unicode normalisation. A native copy compares as bytes.
        body.makeContiguousUTF8()
        return KnowledgeDocument(
            slug: slug, title: DocsText.plain(title), summary: meta["summary"] ?? "", area: (meta["area"] ?? "").lowercased(),
            hasFrontMatter: hasFront, headings: headings, links: links, body: body, modified: nil
        )
    }

    /// The text of a new document.
    public static func newText(title: String, summary: String, area: String) -> String {
        "---\nsummary: \(summary)\narea: \(area)\n---\n# \(title)\n\n"
    }
}
