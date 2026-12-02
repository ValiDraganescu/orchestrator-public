import Foundation

/// `Package.resolved`, version 2 (`pins[].identity` + `location`) and
/// version 1 (`object.pins[].package` + `repositoryURL`), which SwiftPM
/// writes with the same `pins` shape for its v3 files. The item name is
/// the repository URL as OSV's `SwiftURL` ecosystem keys it: scheme +
/// host + path, no `.git`, no trailing slash. Branch- and revision-only
/// pins have no version to match, so they are skipped. The manifest
/// (`Package.swift`) is code, not data, so everything is `direct: false`.
public enum PackageResolvedParser {
    public static func parse(_ text: String, manifest: String? = nil, context: ParseContext = .detached) throws -> [InventoryItem] {
        let obj = try JSONText.object(text)
        let pins: [[String: Any]]
        if let p = obj["pins"] as? [[String: Any]] {
            pins = p
        } else if let object = obj["object"] as? [String: Any], let p = object["pins"] as? [[String: Any]] {
            pins = p
        } else {
            throw LockfileParseError("no pins")
        }
        var items: [InventoryItem] = []
        for pin in pins {
            guard let state = pin["state"] as? [String: Any], let version = state["version"] as? String, !version.isEmpty else { continue }
            if let kind = pin["kind"] as? String, kind != "remoteSourceControl" && kind != "registry" { continue }
            guard let location = (pin["location"] ?? pin["repositoryURL"]) as? String else { continue }
            let name = normalizeRepositoryURL(location)
            guard !name.isEmpty else { continue }
            items.append(context.item(.swiftURL, name, version))
        }
        return items
    }

    /// `https://github.com/Apple/swift-nio.git/` → `https://github.com/apple/swift-nio`
    /// (host lowercased; the path keeps its case, with `.git` and a trailing
    /// slash removed). `git@github.com:a/b.git` → `https://github.com/a/b`.
    public static func normalizeRepositoryURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("git@"), let colon = s.firstIndex(of: ":") {
            let host = s[s.index(s.startIndex, offsetBy: 4)..<colon]
            s = "https://\(host)/\(s[s.index(after: colon)...])"
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix(".git") { s.removeLast(4) }
        guard let components = URLComponents(string: s), let host = components.host else { return s }
        let scheme = (components.scheme ?? "https").lowercased()
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host.lowercased())\(path)"
    }
}
