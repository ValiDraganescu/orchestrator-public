import Foundation

/// JSON lockfiles (`package-lock.json`, `composer.lock`, `Package.resolved`,
/// `bun.lock`, `brew info --json`) through `JSONSerialization`, with the
/// JSONC relaxations `bun.lock` uses (trailing commas, `//` comments).
enum JSONText {
    static func object(_ text: String) throws -> [String: Any] {
        guard let obj = try any(text) as? [String: Any] else { throw LockfileParseError("top level is not an object") }
        return obj
    }

    static func any(_ text: String) throws -> Any {
        let data = Data(text.utf8)
        do {
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            // Second try with the JSONC relaxations.
            let cleaned = Data(stripJSONC(text).utf8)
            do {
                return try JSONSerialization.jsonObject(with: cleaned, options: [.fragmentsAllowed])
            } catch {
                throw LockfileParseError("invalid JSON: \(error.localizedDescription)")
            }
        }
    }

    /// Removes `//` and `/* */` comments outside strings and commas that
    /// precede a closing `]` or `}`.
    static func stripJSONC(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        let chars = Array(text)
        var i = 0
        var inString = false
        var escaped = false
        while i < chars.count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                i += 1
                continue
            }
            if ch == "\"" { inString = true; out.append(ch); i += 1; continue }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            if ch == "," {
                var j = i + 1
                while j < chars.count && chars[j].isWhitespace { j += 1 }
                if j < chars.count && (chars[j] == "]" || chars[j] == "}") { i += 1; continue }
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    /// The keys of `object[key]` when it is an object (`dependencies`,
    /// `devDependencies`, …).
    static func keys(of object: [String: Any], _ key: String) -> [String] {
        (object[key] as? [String: Any]).map { Array($0.keys) } ?? []
    }
}
