import Foundation

/// Which knowledge documents a text talks about (D8, rule 4): its slug or title, at least two
/// of the code names / file names it writes in backticks, or every word of its slug.
enum HomeworkKnowledgeMatch {
    /// A title shorter than this ("Analytics") is a word, not a quote of the title.
    static let shortestTitle = 12
    /// A backticked name in more documents than this is too common to tell one apart.
    static let commonNameDocuments = 3

    struct Prepared {
        let slug: String
        let slugBytes: [UInt8]
        let slugWords: [[UInt8]]
        let titleBytes: [UInt8]?
        let title: String
        let names: Set<String>
    }

    static func prepare(_ documents: [KnowledgeDocument]) -> [Prepared] {
        var namesByDocument: [Set<String>] = []
        var documentsByName: [String: Int] = [:]
        for document in documents {
            var scanner = MentionScanner(limit: 2_000, backticksOnly: true)
            scanner.scan(document.body)
            let names = Set(scanner.candidates.filter { $0.kind != .path }.map(\.text))
            namesByDocument.append(names)
            for name in names { documentsByName[name, default: 0] += 1 }
        }
        return zip(documents, namesByDocument).map { document, names in
            let words = document.slug.split(separator: "-").filter { $0.count >= 2 }.map { Array($0.utf8) }
            let title = document.title.trimmingCharacters(in: .whitespaces)
            return Prepared(
                slug: document.slug,
                slugBytes: Array(document.slug.utf8),
                slugWords: words.count >= 2 ? words : [],
                titleBytes: title.count >= shortestTitle ? Array(title.utf8).map(Byte.lower) : nil,
                title: title,
                names: names.filter { (documentsByName[$0] ?? 0) <= commonNameDocuments }
            )
        }
    }

    /// `lowered` is the text with ASCII letters in lower case; `textNames` the names the text
    /// holds (code names, file names, the file names of its paths), in order.
    static func match(
        _ documents: [Prepared], lowered: UnsafeBufferPointer<UInt8>, textNames: [String], deadline: UInt64
    ) -> (mentions: [(mention: HomeworkMention, score: Int)], cutShort: Bool) {
        var out: [(HomeworkMention, Int)] = []
        for document in documents {
            if DispatchTime.now().uptimeNanoseconds > deadline { return (out, true) }
            var kind: HomeworkMention.Kind?, words: [String] = [], score = 0
            func note(_ k: HomeworkMention.Kind, _ w: [String], _ s: Int) {
                kind = min(kind ?? k, k)
                words += w
                score += s
            }
            if contains(lowered, document.slugBytes, boundary: isSlugByte) { note(.knowledgeName, [document.slug], 1_000) }
            if let title = document.titleBytes, contains(lowered, title, boundary: { Byte.isIdentifier($0) }) {
                note(.knowledgeName, [document.title], 1_000)
            }
            let shared = textNames.filter(document.names.contains)
            if shared.count >= 2 { note(.knowledgeCodeNames, shared, 100 * shared.count) }
            if !document.slugWords.isEmpty, document.slugWords.allSatisfy({ contains(lowered, $0, boundary: Byte.isIdentifier) }) {
                note(.knowledgeSlugWords, document.slugWords.map { String(decoding: $0, as: UTF8.self) }, 10 * document.slugWords.count)
            }
            if let kind {
                out.append((HomeworkMention(target: .knowledge(document.slug), kind: kind, words: words), score))
            }
        }
        return (out, false)
    }

    private static func isSlugByte(_ b: UInt8) -> Bool { Byte.isLetter(b) || Byte.isDigit(b) || b == Byte.dash }

    /// `needle` occurs in `hay` with no `boundary` byte right before or after it.
    static func contains(_ hay: UnsafeBufferPointer<UInt8>, _ needle: [UInt8], boundary: (UInt8) -> Bool) -> Bool {
        guard !needle.isEmpty, let base = hay.baseAddress, hay.count >= needle.count else { return false }
        return needle.withUnsafeBufferPointer { n -> Bool in
            var offset = 0
            while offset <= hay.count - n.count {
                guard let hit = memmem(base + offset, hay.count - offset, n.baseAddress, n.count) else { return false }
                let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                let end = at + n.count
                let leftOK = at == 0 || !boundary(hay[at - 1])
                let rightOK = end == hay.count || !boundary(hay[end])
                if leftOK && rightOK { return true }
                offset = at + 1
            }
            return false
        }
    }
}
