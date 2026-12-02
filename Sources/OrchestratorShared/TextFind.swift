import Foundation

/// What the file viewer's find bar searches for: the text plus the three
/// toggles every editor has (Match Case, Words, Regex). Off by default,
/// so a plain query matches case-insensitively anywhere.
public struct TextFindQuery: Equatable, Sendable {
    public var text: String
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(text: String = "", caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.text = text
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.regex = regex
    }

    public var isEmpty: Bool { text.isEmpty }
}

/// A compiled `TextFindQuery`: one `NSRegularExpression` whatever the
/// options, so every viewer finds, counts and replaces the same way.
///
/// - `^` and `$` anchor at line ends, `.` stops at a line break (VS Code,
///   JetBrains).
/// - Whole word: the match may not touch a letter, digit or `_` on either
///   side.
/// - Empty matches (`^`, `a*` between letters) are skipped: there is
///   nothing to highlight or step to.
/// - Ranges are UTF-16 (`NSRange`), what AppKit text views and `NSString`
///   use.
public struct TextMatcher: @unchecked Sendable {
    public let query: TextFindQuery
    let expression: NSRegularExpression

    /// Counting stops here (the bar shows "10000+").
    public static let limit = 10_000

    public enum Failure: Error, Equatable, Sendable {
        case empty
        case invalidPattern
    }

    public static func compile(_ query: TextFindQuery) -> Result<TextMatcher, Failure> {
        guard !query.text.isEmpty else { return .failure(.empty) }
        var pattern = query.regex ? query.text : NSRegularExpression.escapedPattern(for: query.text)
        if query.wholeWord {
            pattern = "(?<![\\p{L}\\p{N}_])(?:" + pattern + ")(?![\\p{L}\\p{N}_])"
        }
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !query.caseSensitive { options.insert(.caseInsensitive) }
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else {
            return .failure(.invalidPattern)
        }
        return .success(TextMatcher(query: query, expression: expression))
    }

    /// The non-empty matches in `text` (or in `range` of it), in order, at
    /// most `limit`.
    public func ranges(in text: NSString, range: NSRange? = nil, limit: Int = TextMatcher.limit) -> [NSRange] {
        var found: [NSRange] = []
        let searched = range ?? NSRange(location: 0, length: text.length)
        expression.enumerateMatches(in: text as String, options: [.withTransparentBounds], range: searched) { result, _, stop in
            guard let result, result.range.length > 0 else { return }
            found.append(result.range)
            if found.count >= limit { stop.pointee = true }
        }
        return found
    }

    public func ranges(in text: String, limit: Int = TextMatcher.limit) -> [NSRange] {
        ranges(in: text as NSString, limit: limit)
    }

    /// Whether `text` holds a match at all (cheaper than counting).
    public func matches(_ text: String) -> Bool {
        let ns = text as NSString
        var hit = false
        expression.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { result, _, stop in
            if let result, result.range.length > 0 { hit = true; stop.pointee = true }
        }
        return hit
    }

    // MARK: Replace

    /// What the match at `range` becomes. In regex mode `replacement` is a
    /// template: `$1`…`$9` and `$0` are the groups, `\n` / `\t` a line break
    /// / tab, `\\` and `\$` a literal backslash / dollar. Otherwise it is
    /// taken as is.
    public func replacement(forMatchAt range: NSRange, in text: NSString, with replacement: String) -> String {
        guard query.regex else { return replacement }
        let searched = NSRange(location: range.location, length: text.length - range.location)
        guard let result = expression.firstMatch(
            in: text as String, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds], range: searched),
            result.range == range else { return replacement }
        return expression.replacementString(for: result, in: text as String, offset: 0, template: Self.template(replacement))
    }

    /// `text` with every match replaced, and how many were.
    public func replacingAll(in text: String, with replacement: String) -> (text: String, count: Int) {
        let ns = text as NSString
        let found = ranges(in: ns, limit: .max)
        guard !found.isEmpty else { return (text, 0) }
        let out = NSMutableString(string: text)
        for range in found.reversed() {
            out.replaceCharacters(in: range, with: self.replacement(forMatchAt: range, in: ns, with: replacement))
        }
        return (out as String, found.count)
    }

    /// The editors' replacement syntax as an `NSRegularExpression`
    /// template, which knows `$n` and `\` escapes but not `\n` or `\t`.
    static func template(_ replacement: String) -> String {
        var out = ""
        var chars = replacement.makeIterator()
        while let ch = chars.next() {
            guard ch == "\\" else { out.append(ch); continue }
            switch chars.next() {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "\\": out.append("\\\\")
            case "$": out.append("\\$")
            case let other?: out.append("\\"); out.append(other)
            case nil: out.append("\\\\")
            }
        }
        return out
    }
}

extension NSRange {
    /// Index of the first range in sorted, non-overlapping `ranges` that
    /// starts at or after `location` (`ranges.count` when none does).
    public static func firstIndex(in ranges: [NSRange], atOrAfter location: Int) -> Int {
        var low = 0, high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            if ranges[mid].location < location { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
