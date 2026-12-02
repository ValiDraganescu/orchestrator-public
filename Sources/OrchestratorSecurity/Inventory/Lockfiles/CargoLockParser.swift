import Foundation

/// `Cargo.lock` (formats 1 to 4): one `[[package]]` per crate with `name`,
/// `version`, `source`. Entries without a `source` are the workspace's own
/// crates and are skipped. `direct` comes from `Cargo.toml`.
public enum CargoLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let doc = TOMLSubset.parse(text)
        let packages = doc.arrayElements("package")
        guard !packages.isEmpty || doc.root?.entries["version"] != nil else { throw LockfileParseError("not a Cargo.lock") }
        let direct = manifest.map(ManifestDependencies.cargoToml) ?? []
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for p in packages {
            guard let name = p.entries["name"]?.string, let version = p.entries["version"]?.string else { continue }
            guard p.entries["source"]?.string != nil else { continue }
            guard seen.insert("\(name)@\(version)").inserted else { continue }
            items.append(context.item(.crates, name, version, direct: direct.contains(name)))
        }
        return items
    }
}
