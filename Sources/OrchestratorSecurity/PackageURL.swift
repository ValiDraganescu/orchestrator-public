import Foundation

/// A package URL (https://github.com/package-url/purl-spec):
/// `pkg:type/namespace/name@version?qualifiers#subpath`. Only what the
/// matcher needs: the type maps to an `Ecosystem`, namespace + name to the
/// ecosystem's package name.
public struct PackageURL: Hashable, Sendable {
    public var type: String
    public var namespace: String?
    public var name: String
    public var version: String?
    public var qualifiers: [String: String]

    public init?(_ raw: String) {
        var s = Substring(raw.trimmingCharacters(in: .whitespaces))
        guard s.lowercased().hasPrefix("pkg:") else { return nil }
        s = s.dropFirst(4)
        while s.first == "/" { s = s.dropFirst() }
        if let hash = s.firstIndex(of: "#") { s = s[..<hash] }
        var qualifiers: [String: String] = [:]
        if let q = s.firstIndex(of: "?") {
            for pair in s[s.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { qualifiers[kv[0].lowercased()] = kv[1].removingPercentEncoding ?? String(kv[1]) }
            }
            s = s[..<q]
        }
        var version: String?
        if let at = s.lastIndex(of: "@") {
            version = s[s.index(after: at)...].removingPercentEncoding
            s = s[..<at]
        }
        var parts = s.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        guard parts.count >= 2 else { return nil }
        type = parts.removeFirst().lowercased()
        name = parts.removeLast()
        namespace = parts.isEmpty ? nil : parts.joined(separator: "/")
        self.version = version
        self.qualifiers = qualifiers
        if name.isEmpty { return nil }
    }

    /// The OSV ecosystem for the purl type; distro purls carry the release
    /// in `distro` (`pkg:deb/debian/openssl?distro=bookworm` has no
    /// numeric release, so Debian/Alpine map to the family only).
    public var ecosystem: Ecosystem? {
        switch type {
        case "npm": return .npm
        case "golang": return .go
        case "cargo": return .crates
        case "pypi": return .pypi
        case "gem": return .rubyGems
        case "composer": return .packagist
        case "swift": return .swiftURL
        case "deb": return namespace == "ubuntu" ? Ecosystem("Ubuntu") : Ecosystem("Debian")
        case "apk": return Ecosystem("Alpine")
        case "nix": return .nix
        case "brew", "homebrew": return .homebrew
        case "docker", "oci": return .dockerImage
        default: return nil
        }
    }

    /// The name as the ecosystem's lockfile spells it: `@scope/name` for
    /// npm, `golang.org/x/net` for Go, `vendor/pkg` for Composer,
    /// `https://github.com/owner/repo` for Swift, plain `name` elsewhere.
    public var packageName: String {
        switch type {
        case "npm", "golang", "composer", "github":
            return namespace.map { "\($0)/\(name)" } ?? name
        case "swift":
            let path = namespace.map { "\($0)/\(name)" } ?? name
            return path.hasPrefix("http") ? path : "https://\(path)"
        default:
            return name
        }
    }
}
