import Foundation

/// `yarn.lock`, classic (v1) and berry (`__metadata` header).
///
/// Both list one entry per set of requested ranges: the key is
/// `"a@^1.0.0, a@^1.2.0"` (berry: `"a@npm:^1.0.0"`), the body has
/// `version`. Berry's `resolution: "a@npm:1.2.6"` names the real package
/// (aliases), and its workspace (`@workspace:`) and patch entries are the
/// project itself. No dependency graph is kept: yarn hoists, so the
/// lockfile records no path. `direct` comes from `package.json`.
public enum YarnLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let roots = IndentedBlockParser.parse(text)
        let isBerry = roots.contains { $0.key == "__metadata" }
        guard isBerry || text.contains("yarn lockfile v1") || roots.contains(where: { $0["version"] != nil }) else {
            throw LockfileParseError("not a yarn lockfile")
        }
        let direct = manifest.map(ManifestDependencies.packageJSON) ?? []
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for entry in roots where entry.key != "__metadata" {
            guard let versionNode = entry["version"], let rawVersion = versionNode.value else { continue }
            let version = ParseText.unquote(rawVersion)
            var name: String?
            if isBerry, let resolution = entry["resolution"]?.value {
                let res = ParseText.unquote(resolution)
                if res.contains("@workspace:") || res.contains("@patch:") || res.contains("@portal:") || res.contains("@link:") {
                    continue
                }
                name = ParseText.splitNameVersion(res)?.name
            }
            if name == nil {
                // First range of the key: `a@^1.0.0` or `a@npm:^1.0.0`.
                let firstSpec = entry.key.split(separator: ",").first.map { ParseText.unquote($0.trimmingCharacters(in: .whitespaces)) } ?? entry.key
                name = ParseText.splitNameVersion(firstSpec)?.name
            }
            guard let packageName = name, !packageName.isEmpty else { continue }
            if version.hasPrefix("0.0.0-use.local") { continue }
            guard seen.insert("\(packageName)@\(version)").inserted else { continue }
            items.append(context.item(.npm, packageName, version, direct: direct.contains(packageName)))
        }
        return items
    }
}
