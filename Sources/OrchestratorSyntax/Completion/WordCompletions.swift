import Foundation

/// Suggestions from a document's own words and its language's keywords:
/// what every editor offers with no language server and no index (the SQL
/// console), and what a worktree adds under its index's names.
public enum WordCompletions {
    /// The word before `offset`: its start, the typed part, and whether a
    /// single `.` precedes it (member position).
    public static func word(in text: NSString, at offset: Int, language: SyntaxLanguage?) -> (start: Int, prefix: String, afterDot: Bool) {
        let hyphen = language?.completesHyphenatedWords ?? false
        let offset = min(max(offset, 0), text.length)
        var start = offset
        while start > 0, WordCounts.isWordCharacter(text.character(at: start - 1), hyphen: hyphen) { start -= 1 }
        let prefix = text.substring(with: NSRange(location: start, length: offset - start))
        let afterDot = start > 0 && text.character(at: start - 1) == 0x2E && !(start > 1 && text.character(at: start - 2) == 0x2E)
        return (start, prefix, afterDot)
    }

    /// Words of `text` starting with the typed letter (member words after
    /// a dot), commonest first, then keywords; the word being typed is not
    /// offered. `nextID` numbers the items.
    public static func items(in text: NSString, language: SyntaxLanguage?, offset: Int, nextID: inout Int) -> [CodeCompletion] {
        let (start, prefix, afterDot) = word(in: text, at: offset, language: language)
        let hyphen = language?.completesHyphenatedWords ?? false
        var counts = WordCounts.collect(text, hyphen: hyphen)
        var end = offset
        while end < text.length, WordCounts.isWordCharacter(text.character(at: end), hyphen: hyphen) { end += 1 }
        if end > start {
            let typed = text.substring(with: NSRange(location: start, length: end - start))
            if let n = counts.words[typed] { counts.words[typed] = n > 1 ? n - 1 : nil }
            if let n = counts.members[typed] { counts.members[typed] = n > 1 ? n - 1 : nil }
        }
        let range = NSRange(location: start, length: offset - start)
        let first = prefix.utf8.first.map { $0 | 0x20 }
        var items: [CodeCompletion] = []
        var seen = Set<String>()
        let source = afterDot ? counts.members : counts.words
        for (word, _) in source.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key })
        where word != prefix && (first == nil || word.utf8.first.map({ $0 | 0x20 }) == first) {
            seen.insert(word)
            items.append(CodeCompletion(id: nextID, label: word, kind: afterDot ? .property : .text,
                                        sortText: String(format: "1%08d", items.count), insertRange: range, source: .words))
            nextID += 1
        }
        if !afterDot, let language, let first {
            for keyword in language.completionKeywords where keyword.utf8.first.map({ $0 | 0x20 }) == first && seen.insert(keyword).inserted {
                items.append(CodeCompletion(id: nextID, label: keyword, kind: .keyword,
                                            sortText: String(format: "3%08d", items.count), insertRange: range, source: .keyword))
                nextID += 1
            }
        }
        return items
    }
}

/// An editor's completion when its host gives it no worktree: the
/// document's words and the language's keywords.
@MainActor
final class BufferIntelligence: EditorIntelligence {
    private var texts: [String: NSMutableString] = [:]
    private var languages: [String: SyntaxLanguage?] = [:]
    private var nextID = 1

    func documentOpened(path: String, language: SyntaxLanguage?, text: String) {
        texts[path] = NSMutableString(string: text)
        languages[path] = language
    }

    func documentChanged(path: String, replacing range: NSRange, with text: String) {
        guard let buffer = texts[path], NSMaxRange(range) <= buffer.length else { return }
        buffer.replaceCharacters(in: range, with: text)
    }

    func documentClosed(path: String) {
        texts[path] = nil
        languages[path] = nil
    }

    func triggerCharacters(path: String) -> Set<String> { ["."] }

    func complete(path: String, offset: Int, trigger: CompletionTrigger) async -> CompletionAnswer {
        guard let text = texts[path] else { return CompletionAnswer(items: []) }
        let language = languages[path] ?? nil
        let items = WordCompletions.items(in: text, language: language, offset: offset, nextID: &nextID)
        let (_, prefix, afterDot) = WordCompletions.word(in: text, at: offset, language: language)
        return CompletionAnswer(items: items, isIncomplete: prefix.isEmpty && !afterDot)
    }

    func resolve(_ item: CodeCompletion, path: String) async -> CodeCompletion { item }
}

extension BracketSyntax {
    /// Whether the end of `line` (the text from the line's start to the
    /// caret) is inside a comment or a string, by the same lexical rules
    /// as the bracket scan; a line inside a `/* … */` block that starts
    /// with `*` counts as a comment.
    func lineEndContext(_ line: [unichar]) -> (comment: Bool, string: Bool) {
        var i = 0
        let n = line.count
        if let block = blockComment, block.open.first == 0x2F {
            var k = 0
            while k < n, line[k] == 0x20 || line[k] == 0x09 { k += 1 }
            if k < n, line[k] == 0x2A { return (true, false) }
        }
        func starts(_ token: [unichar], _ at: Int) -> Bool {
            guard !token.isEmpty, at + token.count <= n else { return false }
            for t in 0..<token.count where line[at + t] != token[t] { return false }
            return true
        }
        while i < n {
            let c = line[i]
            for token in lineComments where starts(token, i) {
                if hashNeedsWordStart, token == [0x23], i > 0, line[i - 1] != 0x20, line[i - 1] != 0x09 { break }
                return (true, false)
            }
            if let block = blockComment, starts(block.open, i) {
                i += block.open.count
                while i < n, !starts(block.close, i) { i += 1 }
                if i >= n { return (true, false) }
                i += block.close.count
                continue
            }
            if quotes.contains(c) || multilineQuotes.contains(c) || tripleQuotes.contains(c) {
                if c == 0x27, rustChars { i += 1; continue }
                var j = i + 1
                while j < n {
                    if line[j] == 0x5C, backslashEscapes { j += 2; continue }
                    if line[j] == c { break }
                    j += 1
                }
                if j >= n { return (false, true) }
                i = j + 1
                continue
            }
            i += 1
        }
        return (false, false)
    }
}
