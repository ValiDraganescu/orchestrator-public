import Foundation

/// `bun.lock` (the text lockfile, JSONC). `workspaces[""]` is the root
/// manifest's dependency map; `packages` maps an install name (nested ones
/// as `parent/child`) to `["name@version", registry, meta, integrity]`.
/// Workspace packages resolve to `name@workspace:path` and are skipped.
public enum BunLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let obj = try JSONText.object(text)
        guard obj["lockfileVersion"] != nil, let packages = obj["packages"] as? [String: Any] else {
            throw LockfileParseError("not a bun.lock")
        }
        var direct = manifest.map(ManifestDependencies.packageJSON) ?? []
        if let workspaces = obj["workspaces"] as? [String: Any], let root = workspaces[""] as? [String: Any] {
            for key in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
                direct.formUnion(JSONText.keys(of: root, key))
            }
        }
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for installName in packages.keys.sorted() {
            guard let entry = packages[installName] as? [Any], let spec = entry.first as? String else { continue }
            guard let (name, version) = ParseText.splitNameVersion(spec) else { continue }
            if version.contains(":") { continue }   // workspace:, file:, git+…, npm aliases are `name@npm:…`
            guard seen.insert("\(name)@\(version)").inserted else { continue }
            let segments = nestedSegments(installName)
            let isDirect = segments.count == 1 && direct.contains(name)
            items.append(context.item(.npm, name, version, direct: isDirect, depPath: segments.count > 1 ? segments : nil))
        }
        return items
    }

    /// `a/b` → `[a, b]`, but `@s/a/b` → `[@s/a, b]` (a scope's slash is
    /// part of the name).
    static func nestedSegments(_ installName: String) -> [String] {
        var out: [String] = []
        var pending: String?
        for part in installName.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            if let scope = pending {
                out.append(scope + "/" + part)
                pending = nil
            } else if part.hasPrefix("@") {
                pending = part
            } else {
                out.append(part)
            }
        }
        if let scope = pending { out.append(scope) }
        return out
    }
}
