import Foundation

/// One matching line in a file.
public struct ContentHit: Equatable, Hashable, Sendable {
    /// 1-based.
    public var line: Int
    /// The match inside the full line, in UTF-16 units (what `NSTextView`
    /// ranges use), so the editor can select it.
    public var utf16Column: Int
    public var utf16Length: Int
    /// The line for display, leading whitespace dropped and long sides
    /// cut with `…`: `before` + `match` + `after`.
    public var before: String
    public var match: String
    public var after: String
}

/// A file with text hits, relative to the searched checkout.
public struct ContentFileHits: Equatable, Sendable {
    public var path: String
    public var hits: [ContentHit]
    /// More lines matched than `hits` holds (the per-file cap).
    public var truncated: Bool
}

/// A text query compiled for byte-level matching: `*` is any run within
/// one line, `?` one byte, everything else literal. Smart case: a query
/// with an upper-case letter is case-sensitive; otherwise ASCII case is
/// ignored. Leading / trailing `*` change nothing (matching is unanchored).
public struct ContentPattern: Sendable {
    /// Literal pieces between `*`s; `0` in a piece is `?`.
    let pieces: [[UInt8]]
    let caseSensitive: Bool

    /// Bytes `?` stands for in a piece; text files never contain NUL.
    static let anyByte: UInt8 = 0

    /// nil when the query has fewer than two literal characters: every
    /// file would match.
    public init?(_ query: String) {
        caseSensitive = query.contains { $0.isUppercase }
        var pieces: [[UInt8]] = []
        var current: [UInt8] = []
        var literals = 0
        for byte in query.utf8 {
            switch byte {
            case UInt8(ascii: "*"):
                if !current.isEmpty { pieces.append(current) }
                current = []
            case UInt8(ascii: "?"):
                current.append(Self.anyByte)
            default:
                current.append(caseSensitive ? byte : Self.fold(byte))
                literals += 1
            }
        }
        if !current.isEmpty { pieces.append(current) }
        guard literals >= 2 else { return nil }
        // A piece of only `?`s can't start a search; keep it but make sure
        // the first piece has a literal to scan for.
        while let first = pieces.first, first.allSatisfy({ $0 == Self.anyByte }) {
            pieces.removeFirst()
        }
        guard !pieces.isEmpty else { return nil }
        self.pieces = pieces
    }

    @inline(__always) static func fold(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? b + 32 : b
    }
}

public enum ContentSearch {
    /// Files bigger than this aren't searched (the viewer won't open them).
    public static let maxFileBytes = 2_000_000
    public static let maxHitsPerFile = 100

    /// The matching lines of one file; nil for no match, binary, too big
    /// or unreadable.
    public static func search(file url: URL, relativePath: String, pattern: ContentPattern) -> ContentFileHits? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= maxFileBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              !data.isEmpty
        else { return nil }
        return search(data: data, relativePath: relativePath, pattern: pattern)
    }

    public static func search(data: Data, relativePath: String, pattern: ContentPattern) -> ContentFileHits? {
        data.withUnsafeBytes { raw -> ContentFileHits? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count
            // Binary: a NUL in the first 8 KB.
            let probe = min(n, 8192)
            for i in 0..<probe where bytes[i] == 0 { return nil }

            let newline = UInt8(ascii: "\n")
            var hits: [ContentHit] = []
            var truncated = false
            var lineNo = 1
            var lineStart = 0
            var counted = 0 // bytes before this are counted into lineNo / lineStart
            var i = 0
            let first = pattern.pieces[0]
            while i < n {
                guard let at = find(first, in: bytes, from: i, to: n, pattern) else { break }
                // Advance the line counter to `at`.
                while counted < at {
                    if bytes[counted] == newline { lineNo += 1; lineStart = counted + 1 }
                    counted += 1
                }
                var lineEnd = at
                while lineEnd < n && bytes[lineEnd] != newline { lineEnd += 1 }
                var end = at + first.count
                var ok = true
                for piece in pattern.pieces.dropFirst() {
                    guard let next = find(piece, in: bytes, from: end, to: lineEnd, pattern) else { ok = false; break }
                    end = next + piece.count
                }
                if ok {
                    if hits.count == maxHitsPerFile { truncated = true; break }
                    hits.append(hit(bytes, line: lineNo, lineStart: lineStart, lineEnd: lineEnd, start: at, end: end))
                }
                // One hit per line: the next search starts on the next line.
                i = lineEnd + 1
            }
            guard !hits.isEmpty else { return nil }
            return ContentFileHits(path: relativePath, hits: hits, truncated: truncated)
        }
    }

    /// First offset in `from..<to` where `piece` matches (whole piece
    /// inside the range). Never crosses a newline when `to` is a line end.
    @inline(__always)
    private static func find(_ piece: [UInt8], in bytes: UnsafeBufferPointer<UInt8>, from: Int, to: Int, _ pattern: ContentPattern) -> Int? {
        let count = piece.count
        guard count > 0, to - from >= count else { return nil }
        let any = ContentPattern.anyByte
        let fold = !pattern.caseSensitive
        let head = piece[0]
        var i = from
        let last = to - count
        while i <= last {
            let b = fold ? ContentPattern.fold(bytes[i]) : bytes[i]
            if head == any || b == head {
                var j = 1
                while j < count {
                    let p = piece[j]
                    if p != any {
                        let c = fold ? ContentPattern.fold(bytes[i + j]) : bytes[i + j]
                        if c != p { break }
                    } else if bytes[i + j] == UInt8(ascii: "\n") {
                        break
                    }
                    j += 1
                }
                if j == count { return i }
            }
            i += 1
        }
        return nil
    }

    private static let sideBefore = 48
    private static let sideAfter = 160

    private static func hit(_ bytes: UnsafeBufferPointer<UInt8>, line: Int, lineStart: Int, lineEnd: Int, start: Int, end: Int) -> ContentHit {
        func text(_ a: Int, _ b: Int) -> String {
            String(decoding: UnsafeBufferPointer(rebasing: bytes[a..<b]), as: UTF8.self)
        }
        var trimmedEnd = lineEnd
        if trimmedEnd > lineStart, bytes[trimmedEnd - 1] == UInt8(ascii: "\r") { trimmedEnd -= 1 }
        let prefix = text(lineStart, start)
        let match = text(start, min(end, max(trimmedEnd, start)))
        let suffix = end < trimmedEnd ? text(end, trimmedEnd) : ""
        var before = String(prefix.drop(while: { $0 == " " || $0 == "\t" }))
        if before.count > sideBefore { before = "…" + before.suffix(sideBefore) }
        var after = suffix
        if after.count > sideAfter { after = after.prefix(sideAfter) + "…" }
        return ContentHit(
            line: line,
            utf16Column: prefix.utf16.count,
            utf16Length: match.utf16.count,
            before: before,
            match: match,
            after: after
        )
    }
}
