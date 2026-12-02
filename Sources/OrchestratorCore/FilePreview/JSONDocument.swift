import Foundation

/// One value of a parsed JSON document, for the file viewer's JSON tree and
/// formatter. Objects keep their keys in source order and scalars keep their
/// source text (`raw`: a string's escapes, a number's exact digits), so
/// formatting changes only whitespace. A class, so the tree view can use
/// nodes as its outline items.
public final class JSONNode: @unchecked Sendable {
    public enum Kind: Equatable, Sendable {
        case object, array, string, number, bool, null
    }

    public let kind: Kind
    /// The member's key in its object (decoded), or nil.
    public let key: String?
    /// The key's source text, quotes and escapes included.
    public let rawKey: String?
    /// The element's index in its array, or nil.
    public let index: Int?
    /// A scalar's source text: `"a\nb"` with its quotes and escapes, `1e3`.
    public let raw: String
    /// A string's decoded value; nil for every other kind.
    public let string: String?
    public let children: [JSONNode]
    /// The 1-based source line the value starts on.
    public let line: Int
    public private(set) weak var parent: JSONNode?

    init(kind: Kind, key: String?, rawKey: String? = nil, index: Int?, raw: String = "", string: String? = nil, children: [JSONNode] = [], line: Int) {
        self.kind = kind
        self.key = key
        self.rawKey = rawKey
        self.index = index
        self.raw = raw
        self.string = string
        self.children = children
        self.line = line
        for child in children { child.parent = self }
    }

    public var isContainer: Bool { kind == .object || kind == .array }

    /// The path from the root, JavaScript style: `$.users[3].name`,
    /// `$["first name"]`.
    public var path: String {
        var parts: [String] = []
        var node: JSONNode? = self
        while let current = node, current.parent != nil {
            if let key = current.key {
                parts.append(Self.isIdentifier(key) ? ".\(key)" : "[\(Self.quote(key))]")
            } else if let index = current.index {
                parts.append("[\(index)]")
            }
            node = current.parent
        }
        return "$" + parts.reversed().joined()
    }

    /// The value as it'd be copied: a string unquoted, anything else as
    /// formatted JSON.
    public var copyText: String {
        if let string { return string }
        return isContainer ? JSONFormatter.print(self, indent: 2) : raw
    }

    private static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first == "_" || first == "$" || CharacterSet.letters.contains(first) else { return false }
        return key.unicodeScalars.allSatisfy { $0 == "_" || $0 == "$" || CharacterSet.alphanumerics.contains($0) }
    }

    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

/// Why a JSON text didn't parse, and where (1-based).
public struct JSONParseError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public let line: Int
    public let column: Int

    public init(message: String, line: Int, column: Int) {
        self.message = message
        self.line = line
        self.column = column
    }

    public var description: String { "\(message) at line \(line), column \(column)" }
}

/// A recursive-descent JSON parser over UTF-8. Strict JSON, plus what
/// config files use: `//` and `/* */` comments and trailing commas
/// (`tsconfig.json`, `.jsonc`). `hasComments` says whether any were seen,
/// because formatting would drop them.
public struct JSONDocument: Sendable {
    public let root: JSONNode
    public let hasComments: Bool

    /// Nesting deeper than this is an error rather than a stack overflow.
    static let maxDepth = 512

    public static func parse(_ text: String) throws -> JSONDocument {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipBOM()
        parser.skipSpace()
        guard parser.i < parser.bytes.count else { throw parser.error("Empty document") }
        let root = try parser.value(key: nil, index: nil, depth: 0)
        parser.skipSpace()
        if parser.i < parser.bytes.count { throw parser.error("Unexpected text after the value") }
        return JSONDocument(root: root, hasComments: parser.sawComment)
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0
        var line = 1
        var lineStart = 0
        var sawComment = false

        init(bytes: [UInt8]) { self.bytes = bytes }

        func error(_ message: String) -> JSONParseError {
            // Column in characters, not bytes.
            let column = String(decoding: bytes[lineStart..<min(i, bytes.count)], as: UTF8.self).count + 1
            return JSONParseError(message: message, line: line, column: column)
        }

        mutating func skipBOM() {
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3; lineStart = 3 }
        }

        mutating func newline() {
            line += 1
            lineStart = i + 1
        }

        mutating func skipSpace() {
            while i < bytes.count {
                switch bytes[i] {
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"):
                    i += 1
                case UInt8(ascii: "\n"):
                    newline()
                    i += 1
                case UInt8(ascii: "/") where i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "/"):
                    sawComment = true
                    while i < bytes.count, bytes[i] != UInt8(ascii: "\n") { i += 1 }
                case UInt8(ascii: "/") where i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "*"):
                    sawComment = true
                    i += 2
                    while i < bytes.count, !(bytes[i] == UInt8(ascii: "*") && i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "/")) {
                        if bytes[i] == UInt8(ascii: "\n") { newline() }
                        i += 1
                    }
                    i = min(i + 2, bytes.count)
                default:
                    return
                }
            }
        }

        mutating func value(key: String?, rawKey: String? = nil, index: Int?, depth: Int) throws -> JSONNode {
            guard depth < JSONDocument.maxDepth else { throw error("Nested too deeply") }
            guard i < bytes.count else { throw error("Unexpected end of document") }
            let startLine = line
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var members: [JSONNode] = []
                var seenKeys = 0
                while true {
                    skipSpace()
                    guard i < bytes.count else { throw error("Unclosed object") }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; break }
                    if seenKeys > 0 {
                        guard bytes[i] == UInt8(ascii: ",") else { throw error("Expected , or } in object") }
                        i += 1
                        skipSpace()
                        // A trailing comma.
                        if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; break }
                    }
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw error("Expected a quoted key") }
                    let (rawName, name) = try string()
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw error("Expected : after key") }
                    i += 1
                    skipSpace()
                    members.append(try value(key: name, rawKey: rawName, index: nil, depth: depth + 1))
                    seenKeys += 1
                }
                return JSONNode(kind: .object, key: key, rawKey: rawKey, index: index, children: members, line: startLine)
            case UInt8(ascii: "["):
                i += 1
                var elements: [JSONNode] = []
                while true {
                    skipSpace()
                    guard i < bytes.count else { throw error("Unclosed array") }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; break }
                    if !elements.isEmpty {
                        guard bytes[i] == UInt8(ascii: ",") else { throw error("Expected , or ] in array") }
                        i += 1
                        skipSpace()
                        if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; break }
                    }
                    elements.append(try value(key: nil, index: elements.count, depth: depth + 1))
                }
                return JSONNode(kind: .array, key: key, rawKey: rawKey, index: index, children: elements, line: startLine)
            case UInt8(ascii: "\""):
                let (raw, decoded) = try string()
                return JSONNode(kind: .string, key: key, rawKey: rawKey, index: index, raw: raw, string: decoded, line: startLine)
            case UInt8(ascii: "t"):
                try literal("true")
                return JSONNode(kind: .bool, key: key, rawKey: rawKey, index: index, raw: "true", line: startLine)
            case UInt8(ascii: "f"):
                try literal("false")
                return JSONNode(kind: .bool, key: key, rawKey: rawKey, index: index, raw: "false", line: startLine)
            case UInt8(ascii: "n"):
                try literal("null")
                return JSONNode(kind: .null, key: key, rawKey: rawKey, index: index, raw: "null", line: startLine)
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                return JSONNode(kind: .number, key: key, rawKey: rawKey, index: index, raw: try number(), line: startLine)
            default:
                throw error("Unexpected character")
            }
        }

        mutating func literal(_ word: String) throws {
            let utf8 = Array(word.utf8)
            guard bytes.count - i >= utf8.count, Array(bytes[i..<i + utf8.count]) == utf8 else { throw error("Expected \(word)") }
            i += utf8.count
        }

        mutating func number() throws -> String {
            let start = i
            func digits() -> Int {
                let from = i
                while i < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i]) { i += 1 }
                return i - from
            }
            if bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard digits() > 0 else { throw error("Expected a digit") }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard digits() > 0 else { throw error("Expected a digit after .") }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard digits() > 0 else { throw error("Expected an exponent") }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        /// A quoted string at `i`: its source text and its decoded value.
        mutating func string() throws -> (raw: String, value: String) {
            let start = i
            i += 1
            var decoded: [UInt8] = []
            var scalars = String.UnicodeScalarView()
            var escaped = false
            func flush() {
                if !decoded.isEmpty {
                    scalars.append(contentsOf: String(decoding: decoded, as: UTF8.self).unicodeScalars)
                    decoded.removeAll(keepingCapacity: true)
                }
            }
            while true {
                guard i < bytes.count else { throw error("Unclosed string") }
                let byte = bytes[i]
                if byte == UInt8(ascii: "\"") { i += 1; break }
                if byte == UInt8(ascii: "\n") { throw error("Line break inside a string") }
                if byte == UInt8(ascii: "\\") {
                    escaped = true
                    i += 1
                    guard i < bytes.count else { throw error("Unclosed string") }
                    switch bytes[i] {
                    case UInt8(ascii: "\""): decoded.append(UInt8(ascii: "\""))
                    case UInt8(ascii: "\\"): decoded.append(UInt8(ascii: "\\"))
                    case UInt8(ascii: "/"): decoded.append(UInt8(ascii: "/"))
                    case UInt8(ascii: "b"): decoded.append(0x08)
                    case UInt8(ascii: "f"): decoded.append(0x0C)
                    case UInt8(ascii: "n"): decoded.append(UInt8(ascii: "\n"))
                    case UInt8(ascii: "r"): decoded.append(UInt8(ascii: "\r"))
                    case UInt8(ascii: "t"): decoded.append(UInt8(ascii: "\t"))
                    case UInt8(ascii: "u"):
                        var code = try hex4()
                        // A surrogate pair is two escapes.
                        if (0xD800...0xDBFF).contains(code), i + 2 < bytes.count, bytes[i + 1] == UInt8(ascii: "\\"), bytes[i + 2] == UInt8(ascii: "u") {
                            i += 2
                            let low = try hex4()
                            if (0xDC00...0xDFFF).contains(low) { code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00) }
                        }
                        flush()
                        scalars.append(Unicode.Scalar(code) ?? "\u{FFFD}")
                    default:
                        throw error("Unknown escape")
                    }
                    i += 1
                    continue
                }
                decoded.append(byte)
                i += 1
            }
            let raw = String(decoding: bytes[start..<i], as: UTF8.self)
            if !escaped { return (raw, String(raw.dropFirst().dropLast())) }
            flush()
            return (raw, String(scalars))
        }

        /// The four hex digits after `\u`; leaves `i` on the last.
        mutating func hex4() throws -> UInt32 {
            guard i + 4 < bytes.count else { throw error("Bad \\u escape") }
            var value: UInt32 = 0
            for offset in 1...4 {
                guard let digit = Character(UnicodeScalar(bytes[i + offset])).hexDigitValue else {
                    throw error("Bad \\u escape")
                }
                value = value * 16 + UInt32(digit)
            }
            i += 4
            return value
        }
    }
}

/// Re-prints a JSON document: `format` with an indent, `minify` without
/// whitespace. Keys keep their order and scalars their exact source text,
/// so only whitespace changes. Empty objects and arrays stay `{}` / `[]`.
public enum JSONFormatter {
    public enum Failure: Error, Equatable, Sendable {
        case invalid(JSONParseError)
        /// Comments would be dropped.
        case hasComments
    }

    public static func format(_ text: String, indent: Int = 2) -> Result<String, Failure> {
        reprint(text) { print($0, indent: indent) + (text.hasSuffix("\n") ? "\n" : "") }
    }

    public static func minify(_ text: String) -> Result<String, Failure> {
        reprint(text) { print($0, indent: nil) + (text.hasSuffix("\n") ? "\n" : "") }
    }

    private static func reprint(_ text: String, _ body: (JSONNode) -> String) -> Result<String, Failure> {
        do {
            let document = try JSONDocument.parse(text)
            if document.hasComments { return .failure(.hasComments) }
            return .success(body(document.root))
        } catch let error as JSONParseError {
            return .failure(.invalid(error))
        } catch {
            return .failure(.invalid(JSONParseError(message: "\(error)", line: 1, column: 1)))
        }
    }

    /// `indent` spaces per level, or nil for no whitespace at all.
    public static func print(_ node: JSONNode, indent: Int?) -> String {
        var out = ""
        write(node, indent: indent, level: 0, into: &out)
        return out
    }

    private static func write(_ node: JSONNode, indent: Int?, level: Int, into out: inout String) {
        switch node.kind {
        case .object, .array:
            let (open, close): (String, String) = node.kind == .object ? ("{", "}") : ("[", "]")
            guard !node.children.isEmpty else { out += open + close; return }
            out += open
            for (offset, child) in node.children.enumerated() {
                if offset > 0 { out += "," }
                if let indent {
                    out += "\n" + String(repeating: " ", count: indent * (level + 1))
                }
                if node.kind == .object, let key = child.key {
                    out += (child.rawKey ?? JSONNode.quote(key)) + (indent == nil ? ":" : ": ")
                }
                write(child, indent: indent, level: level + 1, into: &out)
            }
            if let indent { out += "\n" + String(repeating: " ", count: indent * level) }
            out += close
        default:
            out += node.raw
        }
    }
}
