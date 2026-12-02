import Foundation

/// How well a file's name (or, for a query with `/`, its relative path)
/// matches a Search Everywhere query. Case never matters for names.
///
/// - `*` matches any run, `?` one character, a space is a `*`.
/// - Without wildcards: exact name › prefix › substring › camel humps
///   (`gcm` and `GitChMod` both find `GitChangesModel.swift`).
/// - The extension is out of reach unless the query has a `.`
///   (`searchable(_:for:)`).
public struct NameMatch: Equatable, Sendable {
    public var score: Int
    /// Matched character offsets in the matched string (the name, or the
    /// relative path for a path query), merged and ascending.
    public var ranges: [Range<Int>]
}

public enum NameMatcher {
    /// Scores tiers apart so a tier never overtakes the one above it.
    static let exact = 1000, prefix = 800, substring = 600, hump = 400, wildcard = 300

    /// Whether `query` matches against the whole relative path.
    public static func isPathQuery(_ query: String) -> Bool { query.contains("/") }

    /// What a query is matched against: the name (or path) without its
    /// extension, so `md` doesn't find every Markdown file (the type filter
    /// does that). A query with a `.` (`Package.swift`, `*.scm`) sees the
    /// whole name. Dotfiles (`.gitignore`) keep their name. The result is a
    /// prefix of `target`, so match offsets stay valid in it.
    public static func searchable(_ target: String, for query: String) -> String {
        guard !query.contains("."), let dot = target.lastIndex(of: ".") else { return target }
        let nameStart = target.lastIndex(of: "/").map { target.index(after: $0) } ?? target.startIndex
        guard dot > nameStart else { return target }
        return String(target[..<dot])
    }

    public static func match(_ query: String, in target: String) -> NameMatch? {
        let q = Array(query.trimmingCharacters(in: .whitespaces).lowercased())
        guard !q.isEmpty else { return nil }
        let original = Array(target)
        let t = Array(target.lowercased())
        // Lowercasing can change the length (rare non-ASCII); then the
        // offsets wouldn't line up, so fall back to the original's.
        let lower = t.count == original.count ? t : original.map { Character($0.lowercased()) }
        if q.contains(where: { $0 == "*" || $0 == "?" || $0 == " " }) {
            return wildcardMatch(q, lower, original)
        }
        return plainMatch(q, lower, original)
    }

    // MARK: Plain

    private static func plainMatch(_ q: [Character], _ t: [Character], _ original: [Character]) -> NameMatch? {
        let stem = t.firstIndex(of: ".").map { Array(t[..<$0]) } ?? t
        if t == q || (stem == q && !stem.isEmpty) {
            return NameMatch(score: exact - t.count, ranges: [0..<q.count])
        }
        if t.starts(with: q) {
            return NameMatch(score: prefix - t.count, ranges: [0..<q.count])
        }
        if let at = firstIndex(of: q, in: t) {
            let boundary = isWordStart(at, original) ? 50 : 0
            return NameMatch(score: substring + boundary - at - t.count, ranges: [at..<(at + q.count)])
        }
        var failed = Set<Int>()
        if let ranges = hump(q, 0, t, original, from: 0, previous: nil, failed: &failed) {
            let merged = merge(ranges)
            return NameMatch(score: hump - merged.count * 10 - t.count, ranges: merged)
        }
        return nil
    }

    /// Each query character continues the previous match or starts a word.
    /// The first must start a word. Failed (query, target) states are
    /// remembered, so this stays O(query × target).
    private static func hump(_ q: [Character], _ qi: Int, _ t: [Character], _ original: [Character],
                             from start: Int, previous: Int?, failed: inout Set<Int>) -> [Range<Int>]? {
        if qi == q.count { return [] }
        if start >= t.count { return nil }
        // Contiguous first: `GitCh` should take `Ch`, not hop to a later word.
        if let previous, previous + 1 < t.count, t[previous + 1] == q[qi] {
            let key = qi * 4096 + previous + 1
            if !failed.contains(key) {
                if let rest = hump(q, qi + 1, t, original, from: previous + 2, previous: previous + 1, failed: &failed) {
                    return [(previous + 1)..<(previous + 2)] + rest
                }
                failed.insert(key)
            }
        }
        var j = start
        while j < t.count {
            if t[j] == q[qi], isWordStart(j, original) {
                let key = qi * 4096 + j
                if !failed.contains(key) {
                    if let rest = hump(q, qi + 1, t, original, from: j + 1, previous: j, failed: &failed) {
                        return [j..<(j + 1)] + rest
                    }
                    failed.insert(key)
                }
            }
            j += 1
        }
        return nil
    }

    // MARK: Wildcard

    private enum Token: Equatable { case any, one, char(Character) }

    private static func wildcardMatch(_ q: [Character], _ t: [Character], _ original: [Character]) -> NameMatch? {
        var tokens: [Token] = []
        for c in q {
            switch c {
            case "*", " ": if tokens.last != .any { tokens.append(.any) }
            case "?": tokens.append(.one)
            default: tokens.append(.char(c))
            }
        }
        // Unanchored at the start; trailing `*` is implied by the search.
        while tokens.last == .any { tokens.removeLast() }
        while tokens.first == .any { tokens.removeFirst() }
        guard tokens.contains(where: { if case .char = $0 { return true }; return false }) else { return nil }
        var best: [Range<Int>]?
        var bestStart = 0
        for start in 0..<max(t.count, 1) {
            var failed = Set<Int>()
            var matched: [Int] = []
            if glob(tokens, 0, t, start, &matched, &failed) {
                best = merge(matched.map { $0..<($0 + 1) })
                bestStart = start
                break
            }
        }
        guard let best else { return nil }
        let boundary = isWordStart(bestStart, original) ? 50 : 0
        return NameMatch(score: wildcard + boundary - bestStart - t.count, ranges: best)
    }

    /// Tokens from `ti` match `t` starting exactly at `pos`; `matched` gets
    /// the offsets of literal characters.
    private static func glob(_ tokens: [Token], _ ti: Int, _ t: [Character], _ pos: Int,
                             _ matched: inout [Int], _ failed: inout Set<Int>) -> Bool {
        if ti == tokens.count { return true }
        let key = ti * 4096 + pos
        if failed.contains(key) { return false }
        switch tokens[ti] {
        case .any:
            var p = pos
            while p <= t.count {
                let mark = matched.count
                if glob(tokens, ti + 1, t, p, &matched, &failed) { return true }
                matched.removeSubrange(mark...)
                p += 1
            }
        case .one:
            if pos < t.count, glob(tokens, ti + 1, t, pos + 1, &matched, &failed) { return true }
        case .char(let c):
            if pos < t.count, t[pos] == c {
                matched.append(pos)
                if glob(tokens, ti + 1, t, pos + 1, &matched, &failed) { return true }
                matched.removeLast()
            }
        }
        failed.insert(key)
        return false
    }

    // MARK: Helpers

    static func isWordStart(_ i: Int, _ s: [Character]) -> Bool {
        if i == 0 { return true }
        guard i < s.count else { return false }
        let c = s[i], prev = s[i - 1]
        if "._-/ ".contains(prev) { return true }
        if c.isUppercase && (prev.isLowercase || prev.isNumber) { return true }
        if c.isNumber && !prev.isNumber { return true }
        // `URLSession`: the `S` before lower-case letters starts a word.
        if c.isUppercase, prev.isUppercase, i + 1 < s.count, s[i + 1].isLowercase { return true }
        return false
    }

    private static func firstIndex(of needle: [Character], in haystack: [Character]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        var i = 0
        while i + needle.count <= haystack.count {
            if haystack[i] == needle[0], Array(haystack[i..<(i + needle.count)]) == needle { return i }
            i += 1
        }
        return nil
    }

    static func merge(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, last.upperBound >= r.lowerBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }
}
