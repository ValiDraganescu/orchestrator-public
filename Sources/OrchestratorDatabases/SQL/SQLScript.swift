import Foundation

/// What one statement does, as far as the guards care.
public enum StatementKind: String, Sendable, Codable {
    /// SELECT / WITH without data-modifying CTEs / SHOW / VALUES / TABLE /
    /// EXPLAIN without ANALYZE of a write / FETCH.
    case read
    /// INSERT / UPDATE / DELETE / MERGE / COPY … FROM / a WITH holding one,
    /// EXPLAIN ANALYZE of a write, SELECT … INTO, CALL, DO.
    case write
    /// CREATE / ALTER / DROP / TRUNCATE / GRANT / REVOKE / COMMENT / VACUUM /
    /// ANALYZE / REINDEX / CLUSTER / REFRESH / SECURITY LABEL.
    case ddl
    /// BEGIN / COMMIT / ROLLBACK / SAVEPOINT / SET / RESET / PREPARE /
    /// EXECUTE / DEALLOCATE / LISTEN / DISCARD …
    case session

    /// Changes data or schema.
    public var changesSomething: Bool { self == .write || self == .ddl }
}

/// Lexical helpers over SQL text: statement splitting, classification and
/// parameter discovery. Aware of Postgres's quoting: '…' strings (with E''),
/// "…" identifiers, $tag$…$tag$ bodies, -- and nested /* */ comments.
/// Never a parser: anything it can't tell is treated as a write by the
/// guards (`isReadOnly` is conservative).
public enum SQLScript {
    /// The statements of a script, trimmed, without empty ones and without
    /// the trailing `;`.
    public static func split(_ script: String) -> [String] {
        var out: [String] = []
        var current = ""
        scan(script) { token in
            switch token {
            case .semicolon:
                let s = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !strippingComments(s).isEmpty { out.append(s) }
                current = ""
            case .text(let t), .quoted(let t), .comment(let t), .word(let t), .parameter(let t):
                current += t
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !strippingComments(tail).isEmpty { out.append(tail) }
        return out
    }

    public static func classify(_ statement: String) -> StatementKind {
        let words = keywords(statement)
        guard let first = words.first else { return .session }
        switch first {
        case "select":
            // SELECT … INTO new_table creates a table; FOR UPDATE only locks.
            return containsSelectInto(statement) ? .write : .read
        case "with":
            return words.dropFirst().contains(where: { ["insert", "update", "delete", "merge"].contains($0) }) ? .write : .read
        case "show", "values", "table", "fetch", "move", "close", "declare":
            return .read
        case "explain":
            let analyzed = words.contains("analyze") || words.contains("analyse")
            if !analyzed { return .read }
            let rest = words.drop(while: { $0 != "insert" && $0 != "update" && $0 != "delete" && $0 != "merge" })
            return rest.isEmpty ? .read : .write
        case "insert", "update", "delete", "merge", "call", "do", "copy":
            if first == "copy", words.contains("to"), !words.contains("from") { return .read }
            return .write
        case "create", "alter", "drop", "truncate", "grant", "revoke", "comment", "vacuum", "analyze", "analyse",
             "reindex", "cluster", "refresh", "security", "import", "lock", "reassign":
            return .ddl
        case "begin", "start", "commit", "end", "rollback", "abort", "savepoint", "release", "set", "reset",
             "prepare", "execute", "deallocate", "listen", "unlisten", "notify", "discard", "load", "checkpoint":
            return first == "execute" || first == "checkpoint" ? .write : .session
        default:
            return .write
        }
    }

    /// True when every statement of the script only reads. Conservative:
    /// EXECUTE of a prepared statement counts as a write (its body is
    /// unknown here).
    public static func isReadOnly(_ script: String) -> Bool {
        split(script).allSatisfy { stmt in
            let kind = classify(stmt)
            return kind == .read || kind == .session && !keywords(stmt).starts(with: ["set", "session", "authorization"])
        }
    }

    // MARK: - Parameters

    /// A script's parameters in order of first use: `:name` (psql /
    /// JetBrains style) and `$1`. `::type` casts, `:=` and anything inside
    /// strings, identifiers, dollar bodies and comments are not parameters.
    public static func parameters(_ sql: String) -> [String] {
        var seen: [String] = []
        scan(sql) { token in
            if case .parameter(let p) = token {
                let name = String(p.dropFirst())
                if !seen.contains(name) { seen.append(name) }
            }
        }
        return seen
    }

    /// The SQL with `:name` parameters turned into `$n` (numbered by first
    /// use, existing `$n` kept), and the name of each `$n` in order. Mixing
    /// both styles numbers the named ones after the highest `$n`.
    public static func numbered(_ sql: String) -> (sql: String, names: [String]) {
        var positional = 0
        scan(sql) { token in
            if case .parameter(let p) = token, p.hasPrefix("$"), let n = Int(p.dropFirst()) { positional = max(positional, n) }
        }
        var names: [String] = positional > 0 ? (1...positional).map(String.init) : []
        var out = ""
        scan(sql) { token in
            switch token {
            case .parameter(let p) where p.hasPrefix(":"):
                let name = String(p.dropFirst())
                if let idx = names.firstIndex(of: name) {
                    out += "$\(idx + 1)"
                } else {
                    names.append(name)
                    out += "$\(names.count)"
                }
            case .semicolon: out += ";"
            case .text(let t), .quoted(let t), .comment(let t), .word(let t), .parameter(let t): out += t
            }
        }
        return (out, names)
    }

    // MARK: - Lexing

    enum Token {
        case text(String)
        case word(String)
        case quoted(String)
        case comment(String)
        /// `:name` or `$1`, with its sigil.
        case parameter(String)
        case semicolon
    }

    static func scan(_ sql: String, _ emit: (Token) -> Void) {
        let chars = Array(sql)
        var i = 0
        var buffer = ""
        func flush() {
            if !buffer.isEmpty { emit(.text(buffer)); buffer = "" }
        }
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if c == "-" && next == "-" {
                flush()
                var j = i
                while j < chars.count && chars[j] != "\n" { j += 1 }
                emit(.comment(String(chars[i..<j]))); i = j
            } else if c == "/" && next == "*" {
                flush()
                var depth = 0
                var j = i
                repeat {
                    if j + 1 < chars.count && chars[j] == "/" && chars[j + 1] == "*" { depth += 1; j += 2; continue }
                    if j + 1 < chars.count && chars[j] == "*" && chars[j + 1] == "/" { depth -= 1; j += 2; continue }
                    j += 1
                } while depth > 0 && j < chars.count
                emit(.comment(String(chars[i..<min(j, chars.count)]))); i = min(j, chars.count)
            } else if c == "'" || c == "\"" {
                flush()
                // E'…' allows backslash escapes.
                let escapes = c == "'" && i > 0 && (chars[i - 1] == "E" || chars[i - 1] == "e")
                var j = i + 1
                while j < chars.count {
                    if escapes && chars[j] == "\\" { j += 2; continue }
                    if chars[j] == c {
                        if j + 1 < chars.count && chars[j + 1] == c { j += 2; continue }
                        break
                    }
                    j += 1
                }
                let end = min(j + 1, chars.count)
                emit(.quoted(String(chars[i..<end]))); i = end
            } else if c == "$", let tagEnd = dollarTagEnd(chars, i) {
                flush()
                let tag = String(chars[i...tagEnd])
                var j = tagEnd + 1
                var closed = chars.count
                while j < chars.count {
                    if chars[j] == "$", j + tag.count <= chars.count, String(chars[j..<(j + tag.count)]) == tag {
                        closed = j + tag.count; break
                    }
                    j += 1
                }
                emit(.quoted(String(chars[i..<closed]))); i = closed
            } else if c == "$", let n = next, n.isNumber {
                flush()
                var j = i + 1
                while j < chars.count && chars[j].isNumber { j += 1 }
                emit(.parameter(String(chars[i..<j]))); i = j
            } else if c == ":" {
                if next == ":" {
                    buffer += "::"; i += 2
                    // the cast's type name is a word, not a parameter
                    var j = i
                    while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == ".") { j += 1 }
                    buffer += String(chars[i..<j]); i = j
                } else if let n = next, n.isLetter || n == "_", !(i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_" || chars[i - 1] == ":")) {
                    flush()
                    var j = i + 1
                    while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                    emit(.parameter(String(chars[i..<j]))); i = j
                } else {
                    buffer.append(c); i += 1
                }
            } else if c == ";" {
                flush()
                emit(.semicolon); i += 1
            } else if c.isLetter || c == "_" {
                flush()
                var j = i
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                emit(.word(String(chars[i..<j]))); i = j
            } else {
                buffer.append(c); i += 1
            }
        }
        flush()
    }

    /// `$tag$` / `$$` starting at `i`: the index of its closing `$`.
    private static func dollarTagEnd(_ chars: [Character], _ i: Int) -> Int? {
        var j = i + 1
        if j < chars.count, chars[j].isNumber { return nil }
        while j < chars.count {
            if chars[j] == "$" { return j }
            if !(chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { return nil }
            j += 1
        }
        return nil
    }

    /// The statement's words, lower-cased, outside quotes and comments.
    static func keywords(_ statement: String) -> [String] {
        var out: [String] = []
        scan(statement) { token in
            if case .word(let w) = token { out.append(w.lowercased()) }
        }
        return out
    }

    static func strippingComments(_ s: String) -> String {
        var out = ""
        scan(s) { token in
            switch token {
            case .comment: break
            case .semicolon: out += ";"
            case .text(let t), .quoted(let t), .word(let t), .parameter(let t): out += t
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `SELECT a INTO t FROM …` (an INTO before the first FROM).
    private static func containsSelectInto(_ statement: String) -> Bool {
        let words = keywords(statement)
        guard let into = words.firstIndex(of: "into") else { return false }
        guard let from = words.firstIndex(of: "from") else { return true }
        return into < from
    }
}
