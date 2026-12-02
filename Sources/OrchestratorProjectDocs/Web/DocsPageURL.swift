import Foundation

/// The address of a docs page: `orc-docs://<project id>/<path relative to the main checkout>`.
public enum DocsPageURL {
    public static let scheme = "orc-docs"

    /// The URL of a path in a project's main checkout (`docs/features/x/how-it-works.html`).
    public static func url(projectID: UUID, path: String, anchor: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = projectID.uuidString.lowercased()
        components.path = "/" + path.split(separator: "/").joined(separator: "/")
        if let anchor, !anchor.isEmpty { components.fragment = anchor }
        return components.url
    }

    /// The URL of a file under the main checkout; nil when the file is outside it.
    public static func url(projectID: UUID, mainCheckout: URL, file: URL, anchor: String? = nil) -> URL? {
        let root = mainCheckout.resolvingSymlinksInPath().standardizedFileURL.path
        let target = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard target.hasPrefix(root + "/") else { return nil }
        return url(projectID: projectID, path: String(target.dropFirst(root.count + 1)), anchor: anchor)
    }

    /// The parts of an `orc-docs` URL; nil for any other URL.
    public static func parse(_ url: URL) -> DocsLink? {
        guard url.scheme?.lowercased() == scheme, let host = url.host, let id = UUID(uuidString: host) else { return nil }
        let path = url.path.split(separator: "/").joined(separator: "/")
        let anchor = url.fragment.flatMap { $0.isEmpty ? nil : ($0.removingPercentEncoding ?? $0) }
        return DocsLink(projectID: id, path: path, anchor: anchor)
    }

    /// Whether two URLs name the same file (the fragment and query aside).
    public static func sameDocument(_ a: URL, _ b: URL) -> Bool {
        guard let left = parse(a), let right = parse(b) else { return false }
        return left.projectID == right.projectID && left.path == right.path
    }
}

/// A link to a file of a project, as a docs page follows it.
public struct DocsLink: Equatable, Sendable {
    /// What a link points at inside the docs folder.
    public enum Target: Equatable, Sendable {
        /// A file of a feature folder, as a path inside it (`design/01-x.html`); empty for the folder itself.
        case feature(id: String, file: String)
        /// A knowledge document; nil for the folder or its `INDEX.md`.
        case knowledge(slug: String?)
        /// A file of `issues/` (`tasks.md`, `tasks-archive.md`, `resolved-issues.md`…).
        case issues(file: String)
        /// Anything else: `project.md`, a served folder, a file outside the docs.
        case other
    }

    public let projectID: UUID
    /// Relative to the main checkout: `docs/knowledge/glossary.md`.
    public let path: String
    /// The heading id after `#`; nil when the link has none.
    public let anchor: String?

    public init(projectID: UUID, path: String, anchor: String? = nil) {
        self.projectID = projectID
        self.path = path
        self.anchor = anchor
    }

    public var url: URL? { DocsPageURL.url(projectID: projectID, path: path, anchor: anchor) }

    /// The file in a checkout (not checked against the allow-list: `DocsPageResolver` does that).
    public func file(mainCheckout: URL) -> URL { mainCheckout.appendingPathComponent(path) }

    /// What the link points at; `folder` is the docs folder relative to the main checkout.
    public func target(folder: String) -> Target {
        let prefix = folder.split(separator: "/").map(String.init)
        var parts = path.split(separator: "/").map(String.init)
        guard parts.count > prefix.count, Array(parts.prefix(prefix.count)) == prefix else { return .other }
        parts.removeFirst(prefix.count)
        switch parts[0] {
        case "features":
            guard parts.count >= 2, FeatureCatalog.isValidID(parts[1]) else { return .other }
            return .feature(id: parts[1], file: parts.dropFirst(2).joined(separator: "/"))
        case "knowledge":
            guard parts.count == 2, parts[1].hasSuffix(".md"), parts[1] != KnowledgeBase.indexFile else {
                return parts.count <= 2 ? .knowledge(slug: nil) : .other
            }
            return .knowledge(slug: String(parts[1].dropLast(3)))
        case "issues":
            return .issues(file: parts.dropFirst().joined(separator: "/"))
        default:
            return .other
        }
    }
}
