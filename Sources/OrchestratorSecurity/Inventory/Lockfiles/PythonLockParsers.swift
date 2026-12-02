import Foundation

/// `uv.lock`: `[[package]]` with `name`, `version`, `source`. The project
/// itself has an `editable` or `virtual` source and is skipped; its
/// `[package.metadata].requires-dist` names the direct dependencies when
/// no `pyproject.toml` is given. Names come back PEP 503 normalized.
public enum UVLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let doc = TOMLSubset.parse(text)
        guard doc.root?.entries["version"] != nil, doc.root?.entries["requires-python"] != nil || !doc.arrayElements("package").isEmpty else {
            throw LockfileParseError("not a uv.lock")
        }
        var direct = manifest.map(ManifestDependencies.pyprojectToml) ?? []
        var items: [InventoryItem] = []
        var seen = Set<String>()
        // `[package.metadata]` tables follow their `[[package]]`; walk in order.
        var currentIsProject = false
        for t in doc.tables {
            if t.header == "package" && t.isArrayElement {
                guard let rawName = t.entries["name"]?.string, let version = t.entries["version"]?.string else {
                    currentIsProject = false
                    continue
                }
                let source = t.entries["source"]?.table ?? [:]
                currentIsProject = source["editable"] != nil || source["virtual"] != nil || source["workspace"] != nil
                if currentIsProject { continue }
                let name = ParseText.normalizePyPIName(rawName)
                guard seen.insert("\(name)@\(version)").inserted else { continue }
                items.append(context.item(.pypi, name, version))
            } else if t.header == "package.metadata" && currentIsProject && manifest == nil {
                for v in t.entries["requires-dist"]?.array ?? [] {
                    if let n = v.table?["name"]?.string { direct.insert(ParseText.normalizePyPIName(n)) }
                }
                for group in ["requires-dev", "dependency-groups"] {
                    for (_, value) in t.entries[group]?.table ?? [:] {
                        for v in value.array ?? [] {
                            if let n = v.table?["name"]?.string { direct.insert(ParseText.normalizePyPIName(n)) }
                        }
                    }
                }
            } else if t.header.hasPrefix("package.metadata.") && currentIsProject && manifest == nil {
                for (_, value) in t.entries {
                    for v in value.array ?? [] {
                        if let n = v.table?["name"]?.string { direct.insert(ParseText.normalizePyPIName(n)) }
                    }
                }
            }
        }
        return items.map { var i = $0; i.direct = direct.contains(i.name); return i }
    }
}

/// `poetry.lock`: `[[package]]` with `name`, `version`. `direct` comes from
/// `pyproject.toml` (PEP 621 or `[tool.poetry.*]`).
public enum PoetryLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let doc = TOMLSubset.parse(text)
        let packages = doc.arrayElements("package")
        let looksLikePoetry = text.lowercased().contains("poetry") || doc.table("metadata") != nil
            || packages.contains { $0.entries["files"] != nil || $0.entries["python-versions"] != nil }
        guard !packages.isEmpty, looksLikePoetry else { throw LockfileParseError("not a poetry.lock") }
        let direct = manifest.map(ManifestDependencies.pyprojectToml) ?? []
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for p in packages {
            guard let rawName = p.entries["name"]?.string, let version = p.entries["version"]?.string else { continue }
            if let source = p.entries["source"]?.table, source["type"]?.string == "directory" { continue }
            let name = ParseText.normalizePyPIName(rawName)
            guard seen.insert("\(name)@\(version)").inserted else { continue }
            items.append(context.item(.pypi, name, version, direct: direct.contains(name)))
        }
        return items
    }
}

/// `requirements*.txt`: only exact pins (`name==1.2.3`, `name===1.2.3`)
/// become items; ranges, `-e`, `-r`, options and URLs are skipped. Hashes,
/// extras and environment markers are stripped. A pip-compile `# via x`
/// annotation makes the entry transitive with `x › name` as its path;
/// otherwise every pin is direct (the file is the declaration).
public enum RequirementsParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        // Join `\` continuations first.
        var logical: [String] = []
        var pending = ""
        for raw in ParseText.lines(text) {
            var line = String(raw)
            if line.hasSuffix("\\") {
                line.removeLast()
                pending += line
                continue
            }
            logical.append(pending + line)
            pending = ""
        }
        if !pending.isEmpty { logical.append(pending) }

        var items: [InventoryItem] = []
        var seen = Set<String>()
        var i = 0
        while i < logical.count {
            let line = logical[i]
            i += 1
            guard let pin = parsePin(line) else { continue }
            // Following `# via a, b` / `#   b` lines name the requesters.
            var via: [String] = []
            while i < logical.count {
                let t = logical[i].trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("#") else { break }
                var body = t.dropFirst().trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("via") { body = body.dropFirst(3).trimmingCharacters(in: .whitespaces) }
                if body.isEmpty || body.hasPrefix("-r ") || body.hasPrefix("-c ") || body.hasPrefix("-") {
                    i += 1
                    if !body.isEmpty { via.append("") }   // marks "requested by a requirements file" = direct
                    continue
                }
                for part in body.split(separator: ",") {
                    let p = part.trimmingCharacters(in: .whitespaces)
                    if p.hasPrefix("-") { via.append("") } else if !p.isEmpty { via.append(ParseText.normalizePyPIName(p)) }
                }
                i += 1
            }
            guard seen.insert("\(pin.name)@\(pin.version)").inserted else { continue }
            let parents = via.filter { !$0.isEmpty }
            let direct = via.isEmpty || via.contains("")
            let depPath: [String]? = (!direct && !parents.isEmpty) ? [parents[0], pin.name] : nil
            items.append(context.item(.pypi, pin.name, pin.version, direct: direct, depPath: depPath))
        }
        return items
    }

    /// `Name[extra]==1.2.3 ; python_version<"3" --hash=…` → (name, 1.2.3).
    static func parsePin(_ rawLine: String) -> (name: String, version: String)? {
        var line = rawLine
        if let hash = line.firstIndex(of: "#") { line = String(line[..<hash]) }
        if let semi = line.firstIndex(of: ";") { line = String(line[..<semi]) }
        if let opt = line.range(of: " --") { line = String(line[..<opt.lowerBound]) }
        line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("-"), !line.contains("://"), !line.contains(" @ ") else { return nil }
        guard let eq = line.range(of: "==") else { return nil }
        var namePart = String(line[..<eq.lowerBound]).trimmingCharacters(in: .whitespaces)
        var version = String(line[eq.upperBound...]).trimmingCharacters(in: .whitespaces)
        if version.hasPrefix("=") { version.removeFirst() }   // `===`
        if let bracket = namePart.firstIndex(of: "[") { namePart = String(namePart[..<bracket]) }
        // A second specifier (`==1.0,<2`) is not an exact pin of one version.
        if let comma = version.firstIndex(of: ",") { version = String(version[..<comma]) }
        guard !namePart.isEmpty, !version.isEmpty, !version.contains("*"), !namePart.contains(" ") else { return nil }
        guard namePart.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) else { return nil }
        return (ParseText.normalizePyPIName(namePart), version)
    }
}
