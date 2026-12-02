import AppKit
import SwiftTreeSitter
import SwiftTreeSitterLayer

/// Highlights a whole text in one pass, without a text view: tree-sitter's
/// highlights plus injections (Markdown's inline text and fences, HTML's
/// script and style), resolved the way Neon does for the editor, the later
/// token painting over the earlier. For views that draw text themselves
/// (the diff view). Runs on any thread.
public enum SyntaxHighlighter {
    /// One colored span, in UTF-16 units of the text.
    public struct Run: Equatable, Sendable {
        public var range: NSRange
        /// The capture name (`function.method.call`); `SyntaxTheme.color(for:)` colors it.
        public var name: String
    }

    /// The text's runs, in order; empty for a language without a grammar or
    /// when parsing fails.
    public static func runs(in text: String, language: SyntaxLanguage) -> [Run] {
        guard let config = try? SyntaxQueries.configuration(for: language),
              let layer = try? LanguageLayer(
                languageConfig: config,
                configuration: .init(languageProvider: { name in
                    SyntaxLanguage.named(name).flatMap { try? SyntaxQueries.configuration(for: $0) }
                })
              ) else { return [] }
        layer.replaceContent(with: text)
        let length = (text as NSString).length
        guard let highlights = try? layer.highlights(in: NSRange(location: 0, length: length), provider: text.predicateTextProvider) else { return [] }
        return highlights.map { Run(range: $0.range, name: $0.name) }
    }

    /// Each line's colors: for line `i` of `lines` (joined by "\n" to parse),
    /// its spans in UTF-16 units of that line, the later run painting over
    /// the earlier. A character no run covers keeps the text color.
    public static func lineColors(_ lines: [String], language: SyntaxLanguage) -> [[(range: Range<Int>, name: String)]] {
        let text = lines.joined(separator: "\n")
        let runs = runs(in: text, language: language)
        var starts: [Int] = []
        starts.reserveCapacity(lines.count)
        var offset = 0
        for line in lines {
            starts.append(offset)
            offset += (line as NSString).length + 1
        }
        // Paint per character so overlaps resolve last-wins, then merge.
        var out: [[(range: Range<Int>, name: String)]] = Array(repeating: [], count: lines.count)
        guard !runs.isEmpty else { return out }
        var names = [String?](repeating: nil, count: (text as NSString).length)
        for run in runs {
            let end = min(NSMaxRange(run.range), names.count)
            guard run.range.location < end else { continue }
            for i in run.range.location..<end { names[i] = run.name }
        }
        for (index, start) in starts.enumerated() {
            let length = (lines[index] as NSString).length
            var col = 0
            while col < length {
                guard let name = names[start + col] else { col += 1; continue }
                var end = col + 1
                while end < length, names[start + end] == name { end += 1 }
                out[index].append((col..<end, name))
                col = end
            }
        }
        return out
    }
}
