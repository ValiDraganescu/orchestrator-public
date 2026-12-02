import Foundation

/// A compiled regular expression with the few operations the parsers need.
/// The patterns are the Node app's, so the Swift readers split text exactly where it did.
struct Rx: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // The patterns are literals in this target; a bad one is a programming error.
        regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    struct Match {
        let result: NSTextCheckingResult
        let source: NSString

        /// The whole match (0) or a capture group; nil when the group didn't take part.
        subscript(_ group: Int) -> String? {
            let range = result.range(at: group)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }

        var range: NSRange { result.range }
    }

    func first(_ text: String) -> Match? {
        let source = text as NSString
        guard let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return Match(result: result, source: source)
    }

    func all(_ text: String) -> [Match] {
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { Match(result: $0, source: source) }
    }

    func test(_ text: String) -> Bool { first(text) != nil }

    /// Replaces every match. `template` uses `$1` for groups.
    func replace(_ text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    /// Replaces the first match only.
    func replaceFirst(_ text: String, with template: String) -> String {
        guard let match = first(text) else { return text }
        let replacement = regex.replacementString(for: match.result, in: text, offset: 0, template: template)
        return (text as NSString).replacingCharacters(in: match.range, with: replacement)
    }

    /// The pieces of `text` between matches (JavaScript's `split` with a regex).
    func split(_ text: String) -> [String] {
        let source = text as NSString
        var parts: [String] = []
        var start = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            parts.append(source.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        parts.append(source.substring(from: start))
        return parts
    }
}

enum DocsText {
    private static let newline = Rx(#"\r?\n"#)
    private static let bom = "\u{FEFF}"

    /// A text file's content, or nil when it can't be read. Invalid UTF-8 is repaired, not refused.
    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func lines(_ text: String) -> [String] { newline.split(text) }

    static func withoutBOM(_ text: String) -> String {
        text.hasPrefix(bom) ? String(text.dropFirst()) : text
    }

    static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `"value"` or `'value'` without its quotes.
    static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first else { return value }
        return String(value.dropFirst().dropLast())
    }

    /// JavaScript's `a.localeCompare(b)`: collation order, not code point order.
    static func localeCompare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [], range: nil, locale: collation)
    }

    private static let collation = Locale(identifier: "en_US")

    /// A stable sort (JavaScript's `sort` is stable; Swift's makes no such promise).
    static func stableSorted<T>(_ items: [T], by order: (T, T) -> ComparisonResult) -> [T] {
        items.enumerated().sorted { a, b in
            switch order(a.element, b.element) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Code point order, as JavaScript's default `sort()` gives for plain strings.
    static func codeOrder(_ a: String, _ b: String) -> ComparisonResult {
        a == b ? .orderedSame : (a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) ? .orderedAscending : .orderedDescending)
    }

    // The heading ids the pages give a rendered heading: "## D4: …" → d4, else the slug of the text.
    private static let tags = Rx("<[^>]+>")
    private static let nonWord = Rx(#"[^\p{L}\p{N}]+"#)
    private static let edgeDash = Rx("^-|-$")
    private static let inlineLink = Rx(#"!?\[([^\]]*)\]\([^)]*\)"#)
    private static let marks = Rx("[`*_~]")
    private static let idPrefix = Rx(#"^([A-Za-z0-9-]+):\s"#)

    static func slugify(_ text: String) -> String {
        edgeDash.replace(nonWord.replace(tags.replace(text.lowercased(), with: ""), with: "-"), with: "")
    }

    /// Markdown inline marks removed: a link becomes its text, emphasis and code lose their marks.
    static func plain(_ text: String) -> String {
        trim(marks.replace(inlineLink.replace(text, with: "$1"), with: ""))
    }

    static func headingID(_ text: String) -> String {
        let plainText = plain(text)
        return (idPrefix.first(plainText)?[1] ?? slugify(plainText)).lowercased()
    }

    /// Whether `url` is a directory itself (a symlink to one is not).
    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The names in a folder, sorted; empty when it can't be read.
    static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
}
