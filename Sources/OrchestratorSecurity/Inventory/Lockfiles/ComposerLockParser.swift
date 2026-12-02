import Foundation

/// `composer.lock`: `packages` + `packages-dev`, each with `name` and
/// `version`. Branch versions (`dev-main`, `1.x-dev`) have nothing to
/// match and are skipped. `direct` comes from `composer.json`.
public enum ComposerLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let obj = try JSONText.object(text)
        guard obj["packages"] != nil || obj["packages-dev"] != nil else { throw LockfileParseError("not a composer.lock") }
        let direct = manifest.map(ManifestDependencies.composerJSON) ?? []
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for key in ["packages", "packages-dev"] {
            for entry in obj[key] as? [[String: Any]] ?? [] {
                guard let name = entry["name"] as? String, let version = entry["version"] as? String else { continue }
                if version.hasPrefix("dev-") || version.hasSuffix("-dev") { continue }
                guard seen.insert("\(name)@\(version)").inserted else { continue }
                items.append(context.item(.packagist, name, version, direct: direct.contains(name)))
            }
        }
        return items
    }
}
