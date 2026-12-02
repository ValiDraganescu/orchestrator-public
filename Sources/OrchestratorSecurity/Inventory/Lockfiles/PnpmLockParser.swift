import Foundation

/// `pnpm-lock.yaml`, lockfile versions 6 to 9 (5 keys also read).
///
/// - v9: `packages:` keys `name@1.2.3` / `'@scope/name@1.2.3'`; the graph
///   is in `snapshots:` (`name@1.2.3(peer@x)` → `dependencies:`).
/// - v6: `packages:` keys `/name@1.2.3(peer@x)` carrying `dependencies:`.
/// - v5: `/name/1.2.3`.
/// `importers:` lists each workspace package's direct dependencies, so
/// `direct` is true for anything an importer names (the manifest adds to
/// it), and `depPath` is the shortest chain from a direct dependency.
public enum PnpmLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let roots = IndentedBlockParser.parse(text)
        guard let versionNode = roots.first(where: { $0.key == "lockfileVersion" }), let v = versionNode.value else {
            throw LockfileParseError("no lockfileVersion")
        }
        let version = ParseText.unquote(v)
        let major = Int(version.split(separator: ".").first ?? "") ?? 0
        guard (5...9).contains(major) else { throw LockfileParseError("unsupported pnpm lockfileVersion \(version)") }

        var direct = manifest.map(ManifestDependencies.packageJSON) ?? []
        var directVersions: [String] = []   // `name@version` of importer deps (graph roots)
        if let importers = roots.first(where: { $0.key == "importers" }) {
            for importer in importers.children {
                for section in importer.children where Self.dependencySections.contains(section.key) {
                    for dep in section.children {
                        direct.insert(dep.key)
                        if let ver = dep["version"]?.value ?? dep.value, let key = graphKey(name: dep.key, versionSpec: ver) {
                            directVersions.append(key)
                        }
                    }
                }
            }
        } else if let deps = roots.first(where: { $0.key == "dependencies" }) {
            // Single-project v5 lockfiles list them at the top level.
            for dep in deps.children + (roots.first(where: { $0.key == "devDependencies" })?.children ?? []) {
                direct.insert(dep.key)
                if let ver = dep["version"]?.value ?? dep.value, let key = graphKey(name: dep.key, versionSpec: ver) {
                    directVersions.append(key)
                }
            }
        }

        // Every package: graph key (`name@version`) → (name, version).
        var packages: [String: (name: String, version: String)] = [:]
        var order: [String] = []
        var edges: [String: [String]] = [:]
        let graphSource = roots.first { $0.key == "snapshots" } ?? roots.first { $0.key == "packages" }
        for node in roots.first(where: { $0.key == "packages" })?.children ?? [] {
            guard let (name, ver) = splitKey(node.key) else { continue }
            let key = "\(name)@\(ver)"
            if packages[key] == nil { order.append(key) }
            packages[key] = (name, ver)
        }
        for node in graphSource?.children ?? [] {
            guard let (name, ver) = splitKey(node.key) else { continue }
            let key = "\(name)@\(ver)"
            if packages[key] == nil { packages[key] = (name, ver); order.append(key) }
            var children: [String] = []
            for section in node.children where section.key == "dependencies" || section.key == "optionalDependencies" {
                for dep in section.children {
                    if let spec = dep.value, let child = graphKey(name: dep.key, versionSpec: spec) { children.append(child) }
                }
            }
            edges[key, default: []] += children
        }

        let paths = shortestPaths(from: directVersions, edges: edges)
        return order.compactMap { key in
            guard let (name, ver) = packages[key] else { return nil }
            let isDirect = direct.contains(name)
            let path = isDirect ? nil : paths[key]?.compactMap { packages[$0]?.name }
            return context.item(.npm, name, ver, direct: isDirect, depPath: path)
        }
    }

    static let dependencySections: Set<String> = ["dependencies", "devDependencies", "optionalDependencies"]

    /// `/name@1.2.3(peer)` (v6), `name@1.2.3(peer)` (v9), `/name/1.2.3` (v5)
    /// → (name, version). Link/file/git specs give nil.
    static func splitKey(_ rawKey: String) -> (String, String)? {
        var key = rawKey
        if key.hasPrefix("/") { key.removeFirst() }
        key = stripPeers(key)
        if let r = ParseText.splitNameVersion(key), isVersion(r.version) { return (r.name, r.version) }
        // v5: name/version, with a scope `@s/name/1.2.3`.
        if let slash = key.lastIndex(of: "/") {
            let ver = String(key[key.index(after: slash)...])
            let name = String(key[..<slash])
            if isVersion(ver), !name.isEmpty { return (name, ver) }
        }
        return nil
    }

    /// The importer/graph edge `name` + `1.2.3(peer@x)` → `name@1.2.3`;
    /// `link:` / `file:` / `workspace:` specs give nil.
    static func graphKey(name: String, versionSpec: String) -> String? {
        let spec = stripPeers(ParseText.unquote(versionSpec))
        guard isVersion(spec) else { return nil }
        // v9 aliases: `version: '@scope/other@1.0.0'` means the dependency
        // name is an alias and the real package is in the spec.
        if let r = ParseText.splitNameVersion(spec) { return "\(r.name)@\(r.version)" }
        return "\(name)@\(spec)"
    }

    static func stripPeers(_ s: String) -> String {
        guard let paren = s.firstIndex(of: "(") else { return s }
        return String(s[..<paren])
    }

    static func isVersion(_ s: String) -> Bool {
        guard let first = s.first else { return false }
        if s.hasPrefix("link:") || s.hasPrefix("file:") || s.hasPrefix("workspace:") || s.hasPrefix("git") || s.hasPrefix("http") {
            return false
        }
        return first.isNumber || first == "@" || first.isLetter
    }

    /// BFS from the direct dependencies: node → full chain of graph keys
    /// from a root down to and including the node.
    static func shortestPaths(from roots: [String], edges: [String: [String]]) -> [String: [String]] {
        var paths: [String: [String]] = [:]
        var queue: [String] = []
        for r in roots where paths[r] == nil {
            paths[r] = [r]
            queue.append(r)
        }
        var i = 0
        while i < queue.count {
            let node = queue[i]
            i += 1
            let base = paths[node] ?? [node]
            for child in edges[node] ?? [] where paths[child] == nil {
                paths[child] = base + [child]
                queue.append(child)
            }
        }
        return paths
    }
}
