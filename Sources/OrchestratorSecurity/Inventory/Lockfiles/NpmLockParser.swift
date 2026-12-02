import Foundation

/// `package-lock.json` / `npm-shrinkwrap.json`, lockfileVersion 2 and 3.
/// Both carry `packages`: keys are install paths
/// (`node_modules/a/node_modules/b`), so the name is the last segment after
/// `node_modules/` and the nesting is the `depPath` (`a › b`). The root
/// entry (`""`) declares the direct dependencies; workspace entries
/// (`packages/x`, or `link: true`) are the project's own code and skipped.
public enum NpmLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let obj = try JSONText.object(text)
        let version = (obj["lockfileVersion"] as? NSNumber)?.intValue ?? 0
        guard (2...3).contains(version) else { throw LockfileParseError("unsupported npm lockfileVersion \(version)") }
        guard let packages = obj["packages"] as? [String: Any] else { throw LockfileParseError("no packages map") }

        var direct = manifest.map(ManifestDependencies.packageJSON) ?? []
        if let root = packages[""] as? [String: Any] {
            for key in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
                direct.formUnion(JSONText.keys(of: root, key))
            }
        }

        var items: [InventoryItem] = []
        var seen = Set<String>()
        for path in packages.keys.sorted() {
            guard let entry = packages[path] as? [String: Any] else { continue }
            if path.isEmpty || entry["link"] as? Bool == true { continue }
            let segments = pathSegments(path)
            guard let name = segments.last else { continue }
            guard let ver = entry["version"] as? String, !ver.isEmpty else { continue }
            if let resolved = entry["resolved"] as? String, resolved.hasPrefix("file:") { continue }
            let dedupe = "\(name)@\(ver)"
            guard seen.insert(dedupe).inserted else { continue }
            let isDirect = segments.count == 1 && direct.contains(name)
            let depPath = segments.count > 1 ? segments : nil
            items.append(context.item(.npm, name, ver, direct: isDirect, depPath: depPath))
        }
        return items
    }

    /// `node_modules/a/node_modules/@s/b` → `["a", "@s/b"]`; a path with no
    /// `node_modules` (a workspace) → `[]`.
    static func pathSegments(_ path: String) -> [String] {
        var out: [String] = []
        var rest = Substring(path)
        while let r = rest.range(of: "node_modules/") {
            rest = rest[r.upperBound...]
            if let next = rest.range(of: "/node_modules/") {
                out.append(String(rest[..<next.lowerBound]))
                rest = rest[rest.index(after: next.lowerBound)...]
            } else {
                out.append(String(rest))
                break
            }
        }
        return out
    }
}
