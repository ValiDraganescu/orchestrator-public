import Foundation

/// `Dockerfile*`: every base image a build pulls. `FROM [--platform=p]
/// image [AS name]`, with `ARG` defaults substituted (`${NODE_VERSION}`,
/// `$V`, `${V:-fallback}`), stage aliases resolved to their base image
/// (`FROM deps` → the image `deps` was built from), and `scratch` skipped.
/// `COPY --from=stage` lines are not images and are ignored.
public enum DockerfileParser {
    public static func parse(_ text: String) throws -> [ImageReference] {
        var args: [String: String] = [:]
        var stages: [String: ImageReference] = [:]   // alias (lowercased) → base image
        var images: [ImageReference] = []
        var seen = Set<String>()
        var sawFrom = false

        for instruction in instructions(text) {
            let parts = instruction.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let keyword = parts.first?.uppercased() else { continue }
            switch keyword {
            case "ARG":
                // `ARG A=1 B=2` or `ARG A` (no default: leaves `$A` unresolved).
                for decl in parts.dropFirst() {
                    if let eq = decl.firstIndex(of: "=") {
                        let name = String(decl[..<eq])
                        let value = ParseText.unquote(String(decl[decl.index(after: eq)...]))
                        args[name] = substitute(value, args: args)
                    } else if args[decl] == nil {
                        args[decl] = nil
                    }
                }
            case "FROM":
                sawFrom = true
                var platform: String?
                var image: String?
                var alias: String?
                var i = 1
                while i < parts.count {
                    let p = parts[i]
                    if p.lowercased().hasPrefix("--platform=") {
                        platform = substitute(String(p.dropFirst("--platform=".count)), args: args)
                    } else if p.uppercased() == "AS", i + 1 < parts.count {
                        alias = parts[i + 1]
                        i += 1
                    } else if image == nil {
                        image = substitute(p, args: args)
                    }
                    i += 1
                }
                guard let raw = image else { continue }
                if raw.lowercased() == "scratch" {
                    if let alias { stages[alias.lowercased()] = ImageReference(repository: "scratch", tag: "", origin: "") }
                    continue
                }
                let resolved: ImageReference
                if let base = stages[raw.lowercased()] {
                    resolved = base
                } else if let ref = ImageReference.parse(raw, origin: "FROM \(raw)", platform: platform) {
                    resolved = ref
                } else {
                    continue   // unresolved `$VAR` with no default
                }
                if let alias { stages[alias.lowercased()] = resolved }
                if resolved.repository != "scratch", seen.insert(resolved.reference).inserted { images.append(resolved) }
            default:
                break
            }
        }
        guard sawFrom else { throw LockfileParseError("no FROM instruction") }
        return images
    }

    /// Logical instructions: comments dropped, `\` continuations joined,
    /// heredoc bodies skipped.
    static func instructions(_ text: String) -> [String] {
        var out: [String] = []
        var pending = ""
        var heredocEnd: String?
        for raw in ParseText.lines(text) {
            let line = String(raw)
            if let end = heredocEnd {
                if line.trimmingCharacters(in: .whitespaces) == end { heredocEnd = nil }
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || (trimmed.hasPrefix("#") && pending.isEmpty) { continue }
            if trimmed.hasSuffix("\\") {
                pending += String(trimmed.dropLast()) + " "
                continue
            }
            let whole = pending + trimmed
            pending = ""
            out.append(whole)
            if let r = whole.range(of: "<<-?\\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)", options: .regularExpression) {
                var marker = String(whole[r])
                marker = marker.replacingOccurrences(of: "<<", with: "").replacingOccurrences(of: "-", with: "")
                heredocEnd = marker.trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            }
        }
        if !pending.isEmpty { out.append(pending.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    /// `${A}`, `${A:-def}`, `${A-def}`, `$A` → values from `args`; a
    /// variable with no value and no default stays as written.
    static func substitute(_ s: String, args: [String: String]) -> String {
        guard s.contains("$") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            guard s[i] == "$" else { out.append(s[i]); i = s.index(after: i); continue }
            let next = s.index(after: i)
            guard next < s.endIndex else { out.append("$"); break }
            if s[next] == "{" {
                guard let close = s[next...].firstIndex(of: "}") else { out.append(contentsOf: s[i...]); break }
                let body = String(s[s.index(after: next)..<close])
                var name = body
                var fallback: String?
                for sep in [":-", "-", ":+", "+"] {
                    if let r = body.range(of: sep) {
                        name = String(body[..<r.lowerBound])
                        fallback = String(body[r.upperBound...])
                        break
                    }
                }
                if let v = args[name], !v.isEmpty { out += v } else if let fallback, !body.contains("+") { out += fallback } else { out += "${\(body)}" }
                i = s.index(after: close)
            } else {
                var j = next
                while j < s.endIndex, s[j].isLetter || s[j].isNumber || s[j] == "_" { j = s.index(after: j) }
                let name = String(s[next..<j])
                if let v = args[name] { out += v } else { out += "$\(name)" }
                i = j
            }
        }
        return out
    }
}
