import Foundation

/// `go.mod`: `require` lines and blocks (`// indirect` → not direct),
/// `replace` directives applied (a replacement by a local path drops the
/// module: it isn't the published version any more), `exclude` ignored.
/// The `toolchain` line, else the `go` line, becomes the `stdlib` item, as
/// OSV names the Go standard library. Versions keep their leading `v`, as
/// the file (and OSV's Go ecosystem) write them.
public enum GoModParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        var goVersion: String?
        var toolchain: String?
        var requires: [(module: String, version: String, indirect: Bool)] = []
        var replacements: [String: (module: String, version: String?)] = [:]   // old (+ optional version) → new
        var block: String?
        var sawModule = false

        for raw in ParseText.lines(text) {
            var line = String(raw)
            if let c = line.range(of: "//") {
                let comment = line[c.upperBound...]
                let isIndirect = comment.trimmingCharacters(in: .whitespaces).hasPrefix("indirect")
                line = String(line[..<c.lowerBound]) + (isIndirect ? " // indirect" : "")
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let b = block {
                if line == ")" { block = nil; continue }
                handle(directive: b, args: line, requires: &requires, replacements: &replacements)
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let directive = parts.first else { continue }
            let args = parts.count > 1 ? parts[1] : ""
            switch directive {
            case "module": sawModule = true
            case "go": goVersion = args.trimmingCharacters(in: .whitespaces)
            case "toolchain": toolchain = args.trimmingCharacters(in: .whitespaces)
            case "require", "replace", "exclude", "retract", "tool", "godebug":
                if args == "(" { block = directive } else { handle(directive: directive, args: args, requires: &requires, replacements: &replacements) }
            default: break
            }
        }
        guard sawModule || goVersion != nil || !requires.isEmpty else { throw LockfileParseError("not a go.mod") }

        var items: [InventoryItem] = []
        if let std = stdlibVersion(go: goVersion, toolchain: toolchain) {
            items.append(context.item(.go, "stdlib", std, direct: true))
        }
        var seen = Set<String>()
        for req in requires {
            var module = req.module
            var version = req.version
            if let r = replacements["\(module)@\(version)"] ?? replacements[module] {
                guard let v = r.version else { continue }   // local path replacement
                module = r.module
                version = v
            }
            guard seen.insert("\(module)@\(version)").inserted else { continue }
            items.append(context.item(.go, module, version, direct: !req.indirect))
        }
        return items
    }

    private static func handle(directive: String, args: String,
                               requires: inout [(module: String, version: String, indirect: Bool)],
                               replacements: inout [String: (module: String, version: String?)]) {
        switch directive {
        case "require":
            var parts = args.split(separator: " ").map(String.init)
            let indirect = parts.count >= 4 && parts[parts.count - 2] == "//" && parts.last == "indirect"
            if indirect { parts.removeLast(2) }
            guard parts.count >= 2 else { return }
            requires.append((parts[0], parts[1], indirect))
        case "replace":
            guard let arrow = args.range(of: "=>") else { return }
            let lhs = args[..<arrow.lowerBound].split(separator: " ").map(String.init)
            let rhs = args[arrow.upperBound...].split(separator: " ").map(String.init)
            guard let oldModule = lhs.first, let newTarget = rhs.first else { return }
            let key = lhs.count >= 2 ? "\(oldModule)@\(lhs[1])" : oldModule
            let isLocal = newTarget.hasPrefix(".") || newTarget.hasPrefix("/") || rhs.count < 2
            replacements[key] = (newTarget, isLocal ? nil : rhs[1])
        default:
            break
        }
    }

    /// `toolchain go1.26.1` → `1.26.1`; else the `go` line (`1.26` stays
    /// `1.26`, the matcher pads it).
    static func stdlibVersion(go: String?, toolchain: String?) -> String? {
        if let t = toolchain, t != "default" {
            var s = t
            if s.hasPrefix("go") { s.removeFirst(2) }
            if let first = s.first, first.isNumber { return s }
        }
        if let g = go, let first = g.first, first.isNumber { return g }
        return nil
    }
}
