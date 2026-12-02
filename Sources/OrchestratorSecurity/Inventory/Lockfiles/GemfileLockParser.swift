import Foundation

/// `Gemfile.lock`: `GEM` / `GIT` sections list `specs:` as
/// `    name (version)` (4 spaces), with each spec's own dependencies
/// indented deeper. `PATH` sections are the project's own gems. A
/// platform suffix (`1.16.0-arm64-darwin`) is dropped, since RubyGems
/// advisories name the plain gem version. `DEPENDENCIES` names the direct
/// gems (the `Gemfile` adds to it).
public enum GemfileLockParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        var direct = manifest.map(ManifestDependencies.gemfile) ?? []
        var specs: [(name: String, version: String)] = []
        var section = ""
        var inSpecs = false
        var sawGemSection = false
        for raw in ParseText.lines(text) {
            if raw.isEmpty { continue }
            let indent = ParseText.indent(raw)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if indent == 0 {
                section = line
                inSpecs = false
                if section == "GEM" || section == "GIT" { sawGemSection = true }
                continue
            }
            switch section {
            case "GEM", "GIT", "PLUGIN SOURCE":
                if indent == 2 {
                    inSpecs = line == "specs:"
                } else if inSpecs && indent == 4, let spec = splitSpec(line) {
                    specs.append(spec)
                }
            case "DEPENDENCIES":
                if indent == 2 {
                    var name = line
                    if let paren = name.firstIndex(of: " ") { name = String(name[..<paren]) }
                    if name.hasSuffix("!") { name.removeLast() }
                    direct.insert(name)
                }
            default:
                break
            }
        }
        guard sawGemSection else { throw LockfileParseError("not a Gemfile.lock") }
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for spec in specs where seen.insert("\(spec.name)@\(spec.version)").inserted {
            items.append(context.item(.rubyGems, spec.name, spec.version, direct: direct.contains(spec.name)))
        }
        return items
    }

    /// `nokogiri (1.16.0-arm64-darwin)` → (nokogiri, 1.16.0).
    static func splitSpec(_ line: String) -> (name: String, version: String)? {
        guard let open = line.firstIndex(of: "("), line.hasSuffix(")") else { return nil }
        let name = line[..<open].trimmingCharacters(in: .whitespaces)
        var version = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
        if let dash = version.firstIndex(of: "-") { version = String(version[..<dash]) }
        guard !name.isEmpty, let first = version.first, first.isNumber else { return nil }
        return (name, version)
    }
}
