import Foundation

/// The identifiers a text uses, counted, and separately the ones written
/// right after a `.` (members), for completing after a dot. Lexical and
/// ASCII-only: fast enough to run over a whole checkout.
public struct WordCounts: Sendable {
    public var words: [String: Int] = [:]
    public var members: [String: Int] = [:]

    static let minLength = 3
    static let maxLength = 80

    /// `hyphen`: `-` is part of a word (CSS).
    static func collect<T: FixedWidthInteger>(_ chars: UnsafeBufferPointer<T>, hyphen: Bool, into counts: inout WordCounts) {
        let length = chars.count
        var i = 0
        @inline(__always) func isStart(_ c: T) -> Bool {
            (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || c == 0x5F || c == 0x24
        }
        @inline(__always) func isPart(_ c: T) -> Bool {
            isStart(c) || (c >= 0x30 && c <= 0x39) || (hyphen && c == 0x2D)
        }
        while i < length {
            let c = chars[i]
            if isStart(c) {
                let start = i
                while i < length, isPart(chars[i]) { i += 1 }
                let count = i - start
                guard count >= minLength, count <= maxLength else { continue }
                var bytes = [UInt8](repeating: 0, count: count)
                for k in 0..<count { bytes[k] = UInt8(truncatingIfNeeded: chars[start + k]) }
                let word = String(decoding: bytes, as: UTF8.self)
                counts.words[word, default: 0] += 1
                if start > 0, chars[start - 1] == 0x2E {
                    counts.members[word, default: 0] += 1
                }
            } else if c >= 0x30 && c <= 0x39 {
                // A number, or a word that starts with a digit: skip it whole.
                while i < length, isPart(chars[i]) { i += 1 }
            } else {
                i += 1
            }
        }
    }

    public static func collect(_ text: NSString, hyphen: Bool) -> WordCounts {
        var counts = WordCounts()
        let length = text.length
        guard length > 0 else { return counts }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: 0, length: length))
        buffer.withUnsafeBufferPointer { collect($0, hyphen: hyphen, into: &counts) }
        return counts
    }

    /// A word character, as `collect` reads them.
    public static func isWordCharacter(_ c: unichar, hyphen: Bool) -> Bool {
        (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39)
            || c == 0x5F || c == 0x24 || (hyphen && c == 0x2D)
    }
}

extension SyntaxLanguage {
    /// `-` is part of an identifier.
    public var completesHyphenatedWords: Bool { self == .css }

    /// Completion offers itself as you type (prose languages only on ⌃Space).
    public var completesWhileTyping: Bool { self != .markdown && self != .markdownInline }

    /// The language's keywords, offered with the words.
    public var completionKeywords: [String] {
        switch self {
        case .javascript, .typescript, .tsx:
            return ["abstract", "async", "await", "break", "case", "catch", "class", "const", "constructor", "continue",
                    "debugger", "declare", "default", "delete", "else", "enum", "export", "extends", "false",
                    "finally", "function", "implements", "import", "instanceof", "interface", "keyof", "namespace",
                    "null", "private", "protected", "public", "readonly", "return", "satisfies", "static", "super",
                    "switch", "this", "throw", "true", "typeof", "undefined", "while", "yield", "boolean",
                    "number", "string", "unknown", "never", "Promise", "Record", "Partial"]
        case .python:
            return ["False", "None", "True", "and", "assert", "async", "await", "break", "class", "continue",
                    "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "import",
                    "lambda", "nonlocal", "not", "pass", "raise", "return", "try", "while", "with", "yield",
                    "self", "print", "isinstance", "len", "range", "dict", "list", "str", "int"]
        case .go:
            return ["break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
                    "for", "func", "goto", "import", "interface", "map", "package", "range", "return",
                    "select", "struct", "switch", "type", "var", "nil", "true", "false", "error", "string",
                    "int64", "bool", "make", "append", "len"]
        case .rust:
            return ["break", "const", "continue", "crate", "else", "enum", "extern", "false", "impl", "loop",
                    "match", "move", "self", "Self", "static", "struct", "super", "trait", "true", "type",
                    "unsafe", "use", "where", "while", "async", "await", "dyn", "Option", "Some", "None",
                    "Result", "String", "Vec", "Box", "println", "format"]
        case .swift:
            return ["actor", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue",
                    "default", "defer", "deinit", "else", "enum", "extension", "fallthrough", "false", "fileprivate",
                    "final", "func", "guard", "import", "init", "inout", "internal", "lazy", "let", "mutating",
                    "nil", "nonisolated", "open", "operator", "override", "private", "protocol", "public",
                    "repeat", "rethrows", "return", "self", "Self", "some", "static", "struct", "subscript",
                    "super", "switch", "throw", "throws", "true", "typealias", "weak", "where", "while",
                    "String", "Int", "Bool", "Double", "Array", "Dictionary", "Optional"]
        case .bash:
            return ["case", "done", "elif", "else", "esac", "export", "for", "function", "local", "readonly",
                    "return", "then", "until", "while", "echo", "printf", "exit", "shift", "source"]
        case .sql:
            return ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "GROUP", "ORDER",
                    "HAVING", "LIMIT", "OFFSET", "INSERT", "INTO", "VALUES", "UPDATE", "DELETE", "CREATE",
                    "TABLE", "INDEX", "ALTER", "DROP", "PRIMARY", "FOREIGN", "REFERENCES", "DISTINCT",
                    "UNION", "CASE", "WHEN", "THEN", "ELSE", "NULL", "NOT", "EXISTS", "BETWEEN", "LIKE",
                    "RETURNING", "WITH", "COUNT", "COALESCE", "DEFAULT", "CONSTRAINT", "UNIQUE"]
        case .json, .yaml:
            return ["true", "false", "null"]
        case .toml:
            return ["true", "false"]
        case .dockerfile:
            return ["FROM", "RUN", "CMD", "COPY", "ADD", "ENV", "ARG", "WORKDIR", "EXPOSE", "ENTRYPOINT",
                    "LABEL", "USER", "VOLUME", "HEALTHCHECK"]
        case .css, .html, .markdown, .markdownInline:
            return []
        }
    }
}
