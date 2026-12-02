import Foundation

/// A name in a text that may point at a file, before it is looked up.
struct MentionCandidate: Hashable {
    enum Kind: Hashable {
        /// Has a `/`: `Sources/A/B.swift`, `/Users/…/B.swift`.
        case path
        /// A name with an extension: `B.swift`.
        case fileName
        /// A word in backticks, or a CamelCase word with two capitals or more.
        case codeName
    }

    let kind: Kind
    let text: String
}

/// Reads a text byte by byte (no regular expression: a 1 MB message is scanned in one pass)
/// and lists its candidate names in the order they first come, each once, at most `limit`.
struct MentionScanner {
    private(set) var candidates: [MentionCandidate] = []
    private var seen = Set<MentionCandidate>()
    let limit: Int
    /// Only names inside backticks (what a knowledge document "writes in backticks").
    let backticksOnly: Bool
    /// More names than `limit`, or the deadline passed: the text was not read to the end.
    private(set) var cutShort = false

    init(limit: Int, backticksOnly: Bool = false) {
        self.limit = limit
        self.backticksOnly = backticksOnly
    }

    /// The longest backtick span looked at; a longer one is read as plain text.
    static let maxSpan = 300

    // Keywords and words of code that name nothing in particular; never looked up.
    static let commonWords: Set<String> = [
        "true", "false", "nil", "null", "none", "self", "Self", "this", "let", "var", "func", "class", "struct",
        "enum", "protocol", "return", "import", "public", "private", "static", "async", "await", "throws",
        "try", "catch", "for", "while", "case", "default", "def", "const", "type", "interface", "function",
        "string", "String", "Int", "Bool", "Double", "Void", "Any", "main", "test", "tests", "the", "and",
    ]

    mutating func scan(_ text: String, deadline: UInt64 = .max) {
        var text = text
        text.withUTF8 { scan($0, deadline: deadline) }
    }

    private mutating func scan(_ bytes: UnsafeBufferPointer<UInt8>, deadline: UInt64) {
        let n = bytes.count
        var i = 0
        var nextClockCheck = 1 << 14
        while i < n {
            if candidates.count >= limit { cutShort = true; return }
            if i >= nextClockCheck {
                nextClockCheck = i + (1 << 14)
                if DispatchTime.now().uptimeNanoseconds > deadline { cutShort = true; return }
            }
            let c = bytes[i]
            if c == Byte.backtick {
                var j = i + 1, spaced = false
                while j < n, j - i <= Self.maxSpan, bytes[j] != Byte.backtick, bytes[j] != Byte.newline {
                    if bytes[j] == Byte.space || bytes[j] == Byte.tab { spaced = true }
                    j += 1
                }
                if j < n, bytes[j] == Byte.backtick, j - i <= Self.maxSpan {
                    let span = UnsafeBufferPointer(rebasing: bytes[(i + 1)..<j])
                    if spaced {
                        if !backticksOnly { plainTokens(span) }
                    } else if !span.isEmpty {
                        code(span)
                    }
                    i = j + 1
                    continue
                }
                i += 1
                continue
            }
            if !backticksOnly, Byte.isToken(c) {
                var j = i
                while j < n, Byte.isToken(bytes[j]) { j += 1 }
                // A URL's path (`https://host/x`) names no file of the checkout.
                let afterScheme = i >= 1 && bytes[i - 1] == Byte.colon && j - i >= 2 && bytes[i] == Byte.slash && bytes[i + 1] == Byte.slash
                if !afterScheme { plain(UnsafeBufferPointer(rebasing: bytes[i..<j])) }
                i = j
                continue
            }
            i += 1
        }
    }

    private mutating func plainTokens(_ bytes: UnsafeBufferPointer<UInt8>) {
        var i = 0
        while i < bytes.count {
            guard Byte.isToken(bytes[i]) else { i += 1; continue }
            var j = i
            while j < bytes.count, Byte.isToken(bytes[j]) { j += 1 }
            plain(UnsafeBufferPointer(rebasing: bytes[i..<j]))
            i = j
        }
    }

    /// A word outside backticks: a path, a file name, or a CamelCase name.
    private mutating func plain(_ raw: UnsafeBufferPointer<UInt8>) {
        let token = Self.trimmed(raw)
        guard token.count >= 3 else { return }
        if token.contains(Byte.slash) {
            add(.path, token)
        } else if token.contains(Byte.dot) {
            if Self.isFileName(token) { add(.fileName, token) }
            for part in Self.parts(token) where Self.isCamelCase(part) { add(.codeName, part) }
        } else if Self.isCamelCase(token) {
            add(.codeName, token)
        }
    }

    /// A word in backticks: a path, a file name, or every identifier in it (`FileIndex.load`).
    private mutating func code(_ raw: UnsafeBufferPointer<UInt8>) {
        // `File.swift:120` → `File.swift`.
        var token = Self.trimmed(raw)
        if let colon = token.firstIndex(of: Byte.colon) { token = Self.trimmed(UnsafeBufferPointer(rebasing: token[..<colon])) }
        guard token.count >= 3 else { return }
        if token.contains(Byte.slash) {
            add(.path, token)
            if backticksOnly, let last = token.split(separator: Byte.slash).last, Self.isFileName(UnsafeBufferPointer(rebasing: last)) {
                add(.fileName, UnsafeBufferPointer(rebasing: last))
            }
            return
        }
        if Self.isFileName(token) { add(.fileName, token) }
        // An all lower-case word in backticks is a command, a key or an English word far more
        // often than code (`tail`, `grep`, `usage` in `kb.usage.observe`): only a word with a
        // capital, a digit or `_` is a code name.
        for part in Self.parts(token) where Self.isIdentifier(part) && Self.looksLikeCode(part) {
            let name = String(decoding: part, as: UTF8.self)
            if !Self.commonWords.contains(name) { add(.codeName, name) }
        }
    }

    private mutating func add(_ kind: MentionCandidate.Kind, _ bytes: UnsafeBufferPointer<UInt8>) {
        add(kind, String(decoding: bytes, as: UTF8.self))
    }

    private mutating func add(_ kind: MentionCandidate.Kind, _ text: String) {
        guard candidates.count < limit else { cutShort = true; return }
        let candidate = MentionCandidate(kind: kind, text: text)
        if seen.insert(candidate).inserted { candidates.append(candidate) }
    }

    // MARK: Byte rules

    /// Without the sentence's `.`, `,` or a closing `-` at its end, and a leading `./`.
    static func trimmed(_ bytes: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        var start = 0, end = bytes.count
        while end > start, bytes[end - 1] == Byte.dot || bytes[end - 1] == Byte.dash || bytes[end - 1] == Byte.comma { end -= 1 }
        while end - start >= 2, bytes[start] == Byte.dot, bytes[start + 1] == Byte.slash { start += 2 }
        return UnsafeBufferPointer(rebasing: bytes[start..<end])
    }

    /// `Name.ext`: a letter or digit before the last dot, an extension of 1 to 10 letters or digits.
    static func isFileName(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let dot = bytes.lastIndex(of: Byte.dot), dot > 0, dot < bytes.count - 1, bytes.count - dot - 1 <= 10 else { return false }
        guard Byte.isIdentifier(bytes[dot - 1]) else { return false }
        var hasLetter = false
        for b in bytes[(dot + 1)...] {
            guard Byte.isIdentifier(b), b != Byte.underscore else { return false }
            if Byte.isLetter(b) { hasLetter = true }
        }
        return hasLetter
    }

    /// The runs of identifier bytes (`A-Z a-z 0-9 _`).
    static func parts(_ bytes: UnsafeBufferPointer<UInt8>) -> [UnsafeBufferPointer<UInt8>] {
        var out: [UnsafeBufferPointer<UInt8>] = []
        var i = 0
        while i < bytes.count {
            guard Byte.isIdentifier(bytes[i]) else { i += 1; continue }
            var j = i
            while j < bytes.count, Byte.isIdentifier(bytes[j]) { j += 1 }
            out.append(UnsafeBufferPointer(rebasing: bytes[i..<j]))
            i = j
        }
        return out
    }

    /// Three bytes or more, starting with a letter or `_`, holding a letter.
    static func isIdentifier(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count >= 3, let first = bytes.first, Byte.isLetter(first) || first == Byte.underscore else { return false }
        return bytes.allSatisfy(Byte.isIdentifier)
    }

    /// Holds a capital, a digit or `_`: `Session`, `runGit`, `docs_kb_show`, not `tail`.
    static func looksLikeCode(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        bytes.contains { ($0 >= 0x41 && $0 <= 0x5A) || Byte.isDigit($0) || $0 == Byte.underscore }
    }

    /// An identifier starting with a letter, with two capitals or more and a lower-case letter.
    static func isCamelCase(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard isIdentifier(bytes), let first = bytes.first, Byte.isLetter(first) else { return false }
        var upper = 0, lower = false
        for b in bytes {
            if b >= 0x41 && b <= 0x5A { upper += 1 } else if b >= 0x61 && b <= 0x7A { lower = true }
        }
        return upper >= 2 && lower
    }
}

enum Byte {
    static let backtick: UInt8 = 0x60, newline: UInt8 = 0x0A, space: UInt8 = 0x20, tab: UInt8 = 0x09
    static let slash: UInt8 = 0x2F, dot: UInt8 = 0x2E, dash: UInt8 = 0x2D, comma: UInt8 = 0x2C
    static let colon: UInt8 = 0x3A, underscore: UInt8 = 0x5F, tilde: UInt8 = 0x7E

    @inline(__always) static func isLetter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
    @inline(__always) static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    @inline(__always) static func isIdentifier(_ b: UInt8) -> Bool { isLetter(b) || isDigit(b) || b == underscore }
    /// What a path or a name is made of.
    @inline(__always) static func isToken(_ b: UInt8) -> Bool { isIdentifier(b) || b == dot || b == slash || b == dash || b == tilde }
    @inline(__always) static func lower(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b + 0x20 : b }
}
