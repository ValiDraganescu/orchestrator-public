import Foundation

/// The names a manifest declares directly, read next to its lockfile to
/// fill `InventoryItem.direct`. Each reader is a pure function over the
/// manifest text and never throws: an unreadable manifest just means no
/// item is marked direct.
enum ManifestDependencies {
    /// `package.json`: dependencies, devDependencies, optionalDependencies,
    /// peerDependencies.
    static func packageJSON(_ text: String) -> Set<String> {
        guard let obj = try? JSONText.object(text) else { return [] }
        var names = Set<String>()
        for key in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
            names.formUnion(JSONText.keys(of: obj, key))
        }
        return names
    }

    /// `Cargo.toml`: `[dependencies]`, `[dev-dependencies]`,
    /// `[build-dependencies]`, `[workspace.dependencies]` and every
    /// `[target.'cfg(…)'.dependencies]`. A `package = "real-name"` rename
    /// counts under the real crate name.
    static func cargoToml(_ text: String) -> Set<String> {
        let doc = TOMLSubset.parse(text)
        var tables: [TOMLSubset.Table] = []
        for header in ["dependencies", "dev-dependencies", "build-dependencies", "workspace.dependencies"] {
            if let t = doc.table(header) { tables.append(t) }
        }
        for suffix in ["dependencies", "dev-dependencies", "build-dependencies"] {
            tables += doc.tables(withPrefix: "target", suffix: suffix)
        }
        var names = Set<String>()
        for t in tables {
            for (key, value) in t.entries {
                if let real = value.table?["package"]?.string { names.insert(real) } else { names.insert(key) }
            }
        }
        // `[dependencies.serde]` table form.
        for t in doc.tables where !t.isArrayElement {
            for prefix in ["dependencies.", "dev-dependencies.", "build-dependencies."] where t.header.hasPrefix(prefix) {
                let name = String(t.header.dropFirst(prefix.count))
                if !name.contains(".") { names.insert(t.entries["package"]?.string ?? name) }
            }
        }
        return names
    }

    /// `pyproject.toml`: PEP 621 `[project].dependencies` and
    /// `[project.optional-dependencies]`, `[dependency-groups]`,
    /// `[tool.uv].dev-dependencies`, `[tool.poetry.dependencies]` and every
    /// `[tool.poetry.group.*.dependencies]`. Names come back PEP 503
    /// normalized.
    static func pyprojectToml(_ text: String) -> Set<String> {
        let doc = TOMLSubset.parse(text)
        var names = Set<String>()
        func addRequirements(_ value: TOMLSubset.Value?) {
            for v in value?.array ?? [] {
                if let s = v.string, let name = requirementName(s) { names.insert(name) }
                // `{ include-group = "x" }` entries in dependency-groups: skipped.
            }
        }
        addRequirements(doc.table("project")?.entries["dependencies"])
        for (_, v) in doc.table("project.optional-dependencies")?.entries ?? [:] { addRequirements(v) }
        for (_, v) in doc.table("dependency-groups")?.entries ?? [:] { addRequirements(v) }
        addRequirements(doc.table("tool.uv")?.entries["dev-dependencies"])
        for t in doc.tables where !t.isArrayElement {
            let h = t.header
            let isPoetryDeps = h == "tool.poetry.dependencies" || h == "tool.poetry.dev-dependencies"
                || (h.hasPrefix("tool.poetry.group.") && h.hasSuffix(".dependencies"))
            guard isPoetryDeps else { continue }
            for key in t.entries.keys where key != "python" { names.insert(ParseText.normalizePyPIName(key)) }
        }
        return names
    }

    /// `requests[security]>=2.0; python_version < "3"` → `requests`.
    static func requirementName(_ requirement: String) -> String? {
        var s = requirement.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s.hasPrefix("-") || s.hasPrefix("#") { return nil }
        if let end = s.firstIndex(where: { " [(<>=!~;@".contains($0) }) { s = String(s[..<end]) }
        return s.isEmpty ? nil : ParseText.normalizePyPIName(s)
    }

    /// `Gemfile` / `gems.rb`: every `gem "name"` call.
    static func gemfile(_ text: String) -> Set<String> {
        var names = Set<String>()
        for line in ParseText.lines(text) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("gem ") || t.hasPrefix("gem(") else { continue }
            var rest = t.dropFirst(3).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("(") { rest.removeFirst() }
            guard let q = rest.first, q == "\"" || q == "'" else { continue }
            let body = rest.dropFirst()
            if let close = body.firstIndex(of: q) { names.insert(String(body[..<close])) }
        }
        return names
    }

    /// `composer.json`: `require` + `require-dev`, minus the platform
    /// pseudo-packages (`php`, `ext-*`, `lib-*`, `composer-plugin-api`).
    static func composerJSON(_ text: String) -> Set<String> {
        guard let obj = try? JSONText.object(text) else { return [] }
        var names = Set<String>()
        for key in ["require", "require-dev"] {
            for name in JSONText.keys(of: obj, key) where isComposerPackage(name) { names.insert(name) }
        }
        return names
    }

    static func isComposerPackage(_ name: String) -> Bool {
        name.contains("/") && !name.hasPrefix("ext-") && !name.hasPrefix("lib-")
    }

    /// Dispatches on the lockfile kind.
    static func names(for kind: LockfileKind, manifest: String) -> Set<String> {
        switch kind {
        case .pnpm, .npm, .yarn, .bun: return packageJSON(manifest)
        case .cargo: return cargoToml(manifest)
        case .uv, .poetry: return pyprojectToml(manifest)
        case .gemfile: return gemfile(manifest)
        case .composer: return composerJSON(manifest)
        case .swiftPackage, .goMod, .requirements, .dockerfile, .compose: return []
        }
    }
}
