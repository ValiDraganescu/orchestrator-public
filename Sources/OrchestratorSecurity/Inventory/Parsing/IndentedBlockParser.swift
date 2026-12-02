import Foundation

/// A node of an indentation-structured file: the YAML subset that
/// `pnpm-lock.yaml`, berry `yarn.lock` and compose files use, and the
/// `key value` form of yarn v1. Flow mappings (`{integrity: …}`) and quoted
/// scalars stay raw in `value`; list items get the key `-`.
struct BlockNode {
    var key: String
    var value: String?
    var children: [BlockNode] = []
    var line: Int

    subscript(_ key: String) -> BlockNode? { children.first { $0.key == key } }

    /// `children` as a key → scalar map (children without a value are
    /// skipped).
    var scalarMap: [String: String] {
        var out: [String: String] = [:]
        for c in children { if let v = c.value { out[c.key] = v } }
        return out
    }
}

/// Parses the indentation tree. Comment lines (`#`) and blank lines are
/// dropped. A multi-line quoted scalar (rare in lockfiles) keeps its first
/// line only.
enum IndentedBlockParser {
    static func parse(_ text: String) -> [BlockNode] {
        var roots: [BlockNode] = []
        // Stack of (indent, path of child indexes) for the open nodes.
        var stack: [(indent: Int, node: BlockNode)] = []

        func close(downTo indent: Int) {
            while let top = stack.last, top.indent >= indent {
                stack.removeLast()
                attach(top.node)
            }
        }
        func attach(_ node: BlockNode) {
            if stack.isEmpty { roots.append(node) } else { stack[stack.count - 1].node.children.append(node) }
        }

        for (i, raw) in ParseText.lines(text).enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = ParseText.indent(raw)
            close(downTo: indent)
            var node = split(trimmed, line: i + 1)
            // `- key: value` opens a list item whose first entry is inline.
            if node.key == "-", let v = node.value, let inner = inlineMapping(v) {
                node.value = nil
                node.children = [BlockNode(key: inner.key, value: inner.value, line: i + 1)]
                // Later lines of the same item are indented past the dash.
                stack.append((indent, node))
                // Re-open the inner entry at dash + 2 so its own children nest.
                let innerNode = node.children.removeLast()
                stack.append((indent + 2, innerNode))
                continue
            }
            stack.append((indent, node))
        }
        close(downTo: 0)
        return roots
    }

    private static func inlineMapping(_ text: String) -> (key: String, value: String?)? {
        let node = split(text, line: 0)
        if node.key == text { return nil }
        return (node.key, node.value)
    }

    /// One trimmed line → key + optional value. Handles `key: value`,
    /// `key:`, `"quoted key": value`, `- item`, and yarn v1's `key value`.
    static func split(_ text: String, line: Int) -> BlockNode {
        if text == "-" { return BlockNode(key: "-", value: nil, line: line) }
        if text.hasPrefix("- ") {
            return BlockNode(key: "-", value: String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces), line: line)
        }
        if let colon = keyColonIndex(text) {
            let key = ParseText.unquote(String(text[..<colon]).trimmingCharacters(in: .whitespaces))
            let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return BlockNode(key: key, value: rest.isEmpty ? nil : stripComment(rest), line: line)
        }
        // yarn v1: `version "1.0.0"`, `resolved "…"`, or a quoted key alone.
        if let space = firstUnquotedSpace(text) {
            let key = ParseText.unquote(String(text[..<space]))
            let rest = text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
            return BlockNode(key: key, value: rest.isEmpty ? nil : rest, line: line)
        }
        return BlockNode(key: ParseText.unquote(text), value: nil, line: line)
    }

    /// The `:` that ends the key: the first one outside quotes that is
    /// followed by a space or the end of the line (so `npm:^1.2` and
    /// `https://…` inside a quoted key don't split).
    private static func keyColonIndex(_ text: String) -> String.Index? {
        var quote: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ":" {
                let next = text.index(after: i)
                if next == text.endIndex || text[next] == " " { return i }
            }
            i = next(i, text)
        }
        return nil
    }

    private static func firstUnquotedSpace(_ text: String) -> String.Index? {
        var quote: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == " " {
                return i
            }
            i = next(i, text)
        }
        return nil
    }

    private static func next(_ i: String.Index, _ text: String) -> String.Index { text.index(after: i) }

    /// Drops a trailing ` # comment` from an unquoted scalar.
    private static func stripComment(_ value: String) -> String {
        if value.hasPrefix("\"") || value.hasPrefix("'") || value.hasPrefix("{") || value.hasPrefix("[") { return value }
        if let r = value.range(of: " #") { return String(value[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return value
    }

    /// `{a: 1, b: x}` → `[a: 1, b: x]`. Values stay raw strings.
    static func flowMapping(_ raw: String) -> [String: String] {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("{"), s.hasSuffix("}") else { return [:] }
        s = String(s.dropFirst().dropLast())
        var out: [String: String] = [:]
        for part in s.split(separator: ",") {
            let node = split(part.trimmingCharacters(in: .whitespaces), line: 0)
            if let v = node.value { out[node.key] = ParseText.unquote(v) }
        }
        return out
    }

    /// `[a, b]` → `["a", "b"]`.
    static func flowList(_ raw: String) -> [String] {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("["), s.hasSuffix("]") else { return [] }
        s = String(s.dropFirst().dropLast())
        return s.split(separator: ",").map { ParseText.unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }
}
