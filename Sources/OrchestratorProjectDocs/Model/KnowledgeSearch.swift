import Foundation

/// One search result.
public struct KnowledgeHit: Sendable, Equatable, Identifiable {
    public let slug: String
    public let title: String
    public let summary: String
    public let area: String
    public let score: Int
    /// The body line that holds the most of the query's words (at most 160 characters); may be empty.
    public let line: String
    public var id: String { slug }
}

extension KnowledgeBase {
    private static let wordBreak = Rx(#"[^\p{L}\p{N}]+"#)
    private static let listMark = Rx(#"^[-*>]\s+|^\d+\.\s+"#)

    /// Ranked search. Every word (two characters or more) must appear somewhere in the document;
    /// the title, slug, summary and area count more than the body. Best first, ties by slug.
    public static func search(_ documents: [KnowledgeDocument], query: String, limit: Int = 10) -> [KnowledgeHit] {
        let words = wordBreak.split(query.lowercased()).filter { $0.count > 1 }
        guard !words.isEmpty else { return [] }
        var hits: [KnowledgeHit] = []
        for document in documents {
            let title = document.title.lowercased(), slug = document.slug.replacingOccurrences(of: "-", with: " ")
            let summary = document.summary.lowercased(), body = document.body.lowercased()
            var score = 0, all = true
            for word in words {
                let s = count(title, word) * 10 + count(slug, word) * 6 + count(summary, word) * 5
                    + count(document.area, word) * 4 + min(count(body, word), 5)
                if s == 0 { all = false; break }
                score += s
            }
            guard all else { continue }
            // The body line that holds the most of the words, first one on a tie.
            var line = "", best = 0
            for raw in DocsText.lines(document.body) {
                let text = DocsText.trim(raw)
                if text.isEmpty || text.hasPrefix("#") || text == "---" { continue }
                let lower = text.lowercased()
                let n = words.filter { lower.contains($0) }.count
                if n > best {
                    best = n
                    line = DocsText.plain(listMark.replaceFirst(text, with: ""))
                }
            }
            hits.append(KnowledgeHit(
                slug: document.slug, title: document.title, summary: document.summary, area: document.area, score: score,
                line: line.count > 160 ? String(line.prefix(159)) + "…" : line
            ))
        }
        let ranked = DocsText.stableSorted(hits) { a, b in
            a.score != b.score ? (a.score > b.score ? .orderedAscending : .orderedDescending) : DocsText.localeCompare(a.slug, b.slug)
        }
        return Array(ranked.prefix(max(0, limit)))
    }

    // How many times `word` occurs in `text`, overlaps included.
    private static func count(_ text: String, _ word: String) -> Int {
        let source = text as NSString
        var n = 0, from = 0
        while from < source.length {
            let found = source.range(of: word, options: .literal, range: NSRange(location: from, length: source.length - from))
            if found.location == NSNotFound { break }
            n += 1
            from = found.location + 1
        }
        return n
    }
}
