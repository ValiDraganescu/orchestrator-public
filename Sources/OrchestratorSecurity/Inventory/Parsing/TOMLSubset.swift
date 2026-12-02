import Foundation

/// The TOML subset lockfiles use: `[table]`, `[[array.of.tables]]`,
/// `key = "string"`, bare/quoted keys, `[ … ]` arrays that may span lines,
/// and `{ … }` inline tables. Enough for `Cargo.lock`, `uv.lock`,
/// `poetry.lock`, `Cargo.toml` and `pyproject.toml`; anything else is kept
/// as its raw text.
enum TOMLSubset {
    indirect enum Value: Equatable {
        case string(String)
        case array([Value])
        case table([String: Value])
        case raw(String)

        var string: String? {
            if case .string(let s) = self { return s }
            if case .raw(let s) = self { return s }
            return nil
        }
        var array: [Value]? {
            if case .array(let a) = self { return a }
            return nil
        }
        var table: [String: Value]? {
            if case .table(let t) = self { return t }
            return nil
        }
    }

    struct Table {
        /// Dotted header, `""` for the root.
        var header: String
        var isArrayElement: Bool
        var entries: [String: Value] = [:]
        /// Keys in file order (entries is a dictionary).
        var order: [String] = []
    }

    struct Document {
        var tables: [Table]

        var root: Table? { tables.first { $0.header.isEmpty } }
        func table(_ header: String) -> Table? { tables.first { $0.header == header && !$0.isArrayElement } }
        func arrayElements(_ header: String) -> [Table] { tables.filter { $0.header == header && $0.isArrayElement } }
        /// Every table under `prefix.` (for `[target.'cfg(…)'.dependencies]`).
        func tables(withPrefix prefix: String, suffix: String) -> [Table] {
            tables.filter { $0.header.hasPrefix(prefix + ".") && $0.header.hasSuffix("." + suffix) }
        }
    }

    static func parse(_ text: String) -> Document {
        var tables: [Table] = [Table(header: "", isArrayElement: false)]
        let lines = ParseText.lines(text)
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[[") , let end = line.range(of: "]]") {
                tables.append(Table(header: cleanHeader(String(line[line.index(line.startIndex, offsetBy: 2)..<end.lowerBound])),
                                    isArrayElement: true))
                continue
            }
            if line.hasPrefix("["), let end = line.lastIndex(of: "]") {
                tables.append(Table(header: cleanHeader(String(line[line.index(after: line.startIndex)..<end])),
                                    isArrayElement: false))
                continue
            }
            guard let eq = equalsIndex(line) else { continue }
            let key = cleanKey(String(line[..<eq]))
            var rest = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            // A multi-line array: gather until the brackets balance.
            if rest.hasPrefix("[") && bracketDepth(rest) > 0 {
                while i < lines.count && bracketDepth(rest) > 0 {
                    rest += "\n" + lines[i]
                    i += 1
                }
            }
            tables[tables.count - 1].entries[key] = value(rest)
            tables[tables.count - 1].order.append(key)
        }
        return Document(tables: tables)
    }

    private static func cleanHeader(_ s: String) -> String {
        s.split(separator: ".").map { cleanKey(String($0)) }.joined(separator: ".")
    }

    private static func cleanKey(_ s: String) -> String { ParseText.unquote(s.trimmingCharacters(in: .whitespaces)) }

    /// `=` outside quotes.
    private static func equalsIndex(_ line: String) -> String.Index? {
        var quote: Character?
        for i in line.indices {
            let ch = line[i]
            if let q = quote { if ch == q { quote = nil } }
            else if ch == "\"" || ch == "'" { quote = ch }
            else if ch == "=" { return i }
        }
        return nil
    }

    /// Net `[`/`{` depth outside strings, ignoring comments.
    private static func bracketDepth(_ s: String) -> Int {
        var depth = 0
        var quote: Character?
        var escaped = false
        for ch in s {
            if let q = quote {
                if escaped { escaped = false } else if ch == "\\" && q == "\"" { escaped = true } else if ch == q { quote = nil }
                continue
            }
            switch ch {
            case "\"", "'": quote = ch
            case "[", "{": depth += 1
            case "]", "}": depth -= 1
            case "#": return depth   // rest of the line is a comment
            default: break
            }
        }
        return depth
    }

    static func value(_ raw: String) -> Value {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"\"\"") || s.hasPrefix("'''") {
            return .string(String(s.dropFirst(3).dropLast(min(3, max(0, s.count - 3)))))
        }
        if s.hasPrefix("\"") || s.hasPrefix("'") {
            // Scalar string: up to the closing quote (a trailing comment may follow).
            let q = s.first!
            var out = ""
            var escaped = false
            for ch in s.dropFirst() {
                if escaped { out.append(ch); escaped = false; continue }
                if ch == "\\" && q == "\"" { escaped = true; continue }
                if ch == q { break }
                out.append(ch)
            }
            return .string(out)
        }
        if s.hasPrefix("[") {
            return .array(splitTopLevel(stripOuter(s)).map { value($0) })
        }
        if s.hasPrefix("{") {
            var table: [String: Value] = [:]
            for part in splitTopLevel(stripOuter(s)) {
                guard let eq = equalsIndex(part) else { continue }
                table[cleanKey(String(part[..<eq]))] = value(String(part[part.index(after: eq)...]))
            }
            return .table(table)
        }
        // Bare value: number, bool, date; trailing comment dropped.
        if let hash = s.firstIndex(of: "#") { return .raw(String(s[..<hash]).trimmingCharacters(in: .whitespaces)) }
        return .raw(s)
    }

    private static func stripOuter(_ s: String) -> String {
        guard s.count >= 2 else { return "" }
        var inner = String(s.dropFirst())
        if let close = lastClosing(inner) { inner = String(inner[..<close]) }
        return inner
    }

    private static func lastClosing(_ s: String) -> String.Index? {
        var depth = 0
        var quote: Character?
        var escaped = false
        for i in s.indices {
            let ch = s[i]
            if let q = quote {
                if escaped { escaped = false } else if ch == "\\" && q == "\"" { escaped = true } else if ch == q { quote = nil }
                continue
            }
            switch ch {
            case "\"", "'": quote = ch
            case "[", "{": depth += 1
            case "]", "}":
                if depth == 0 { return i }
                depth -= 1
            default: break
            }
        }
        return nil
    }

    /// Splits on commas outside strings and nested brackets; comments and
    /// blank parts are dropped.
    private static func splitTopLevel(_ s: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        var inComment = false
        for ch in s {
            if inComment {
                if ch == "\n" { inComment = false }
                continue
            }
            if let q = quote {
                current.append(ch)
                if escaped { escaped = false } else if ch == "\\" && q == "\"" { escaped = true } else if ch == q { quote = nil }
                continue
            }
            switch ch {
            case "\"", "'": quote = ch; current.append(ch)
            case "[", "{": depth += 1; current.append(ch)
            case "]", "}": depth -= 1; current.append(ch)
            case "#": inComment = true
            case ",":
                if depth == 0 { parts.append(current); current = "" } else { current.append(ch) }
            default: current.append(ch)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
