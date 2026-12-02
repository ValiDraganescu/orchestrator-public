import Foundation

/// One container image a project or this Mac refers to:
/// `[registry/]repository[:tag][@sha256:digest]`.
public struct ImageReference: Hashable, Sendable, CustomStringConvertible {
    /// `postgres`, `postgis/postgis`, `ghcr.io/owner/name`.
    public var repository: String
    /// The tag, `latest` when none was written.
    public var tag: String
    public var digest: String?
    /// `--platform` on the FROM line, when given.
    public var platform: String?
    /// Where it was written: `FROM node:24-alpine` (after ARG and stage
    /// resolution) or `services.db.image`.
    public var origin: String

    public init(repository: String, tag: String = "latest", digest: String? = nil, platform: String? = nil, origin: String = "") {
        self.repository = repository
        self.tag = tag
        self.digest = digest
        self.platform = platform
        self.origin = origin
    }

    /// `repo:tag`, `repo:tag@digest`, or `repo@digest` for a digest-only
    /// pin (the forms `docker` commands take).
    public var reference: String {
        var s = repository
        if tag != "latest" || digest == nil { s += ":\(tag)" }
        if let digest { s += "@\(digest)" }
        return s
    }

    public var description: String { reference }

    /// Parses `node:24-alpine`, `ghcr.io/a/b@sha256:…`, `localhost:5000/x:1`
    /// (a port is not a tag). Returns nil for an empty or unresolved
    /// (`$VAR`) reference.
    public static func parse(_ raw: String, origin: String = "", platform: String? = nil) -> ImageReference? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains("$"), !s.contains(" ") else { return nil }
        var rest = s
        var digest: String?
        if let at = rest.firstIndex(of: "@") {
            digest = String(rest[rest.index(after: at)...])
            rest = String(rest[..<at])
        }
        var tag = "latest"
        // The tag's colon is after the last slash.
        let lastSlash = rest.lastIndex(of: "/")
        if let colon = rest.lastIndex(of: ":"), lastSlash.map({ colon > $0 }) ?? true {
            tag = String(rest[rest.index(after: colon)...])
            rest = String(rest[..<colon])
        }
        guard !rest.isEmpty else { return nil }
        if tag.isEmpty { tag = "latest" }
        return ImageReference(repository: rest, tag: tag, digest: digest, platform: platform, origin: origin)
    }

    /// The `docker-image` inventory row.
    public func item(context: ParseContext) -> InventoryItem {
        var path: [String] = [origin.isEmpty ? reference : origin]
        if let digest, !origin.contains(digest) { path[0] += "@\(digest)" }
        return context.item(.dockerImage, repository, tag, direct: true, depPath: path)
    }
}
