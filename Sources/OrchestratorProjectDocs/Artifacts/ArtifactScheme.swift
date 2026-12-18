import Foundation
import WebKit

/// The address of an artifact's file: `orc-artifact://<project id>/<slug>/<path inside its folder>`.
/// A page's own links (`chart.js`, `other.html`) resolve against it, so an artifact can be several
/// files. The host is the project, the first path part the artifact: a page can only ever reach
/// the files and the data of its own artifact.
public enum ArtifactURL {
    public static let scheme = "orc-artifact"

    public static func url(projectID: UUID, slug: String, path: String = ArtifactCatalog.pageFile) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = projectID.uuidString.lowercased()
        components.path = "/" + ([slug] + path.split(separator: "/").map(String.init)).joined(separator: "/")
        return components.url
    }

    /// The project, the artifact and the path inside its folder; nil for any other URL.
    public static func parse(_ url: URL) -> (projectID: UUID, slug: String, path: String)? {
        guard url.scheme?.lowercased() == scheme, let host = url.host, let id = UUID(uuidString: host) else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, ArtifactCatalog.isValidSlug(parts[0]) else { return nil }
        let slug = parts.removeFirst()
        return (id, slug, parts.joined(separator: "/"))
    }

    /// The URL an address typed in the viewer's address bar names: `/reports/q3.html?x=1#top`,
    /// `reports/q3.html` (from the artifact's folder, wherever the page is), `#/orders` (the page
    /// that is open, `current`, with that fragment) or `?tab=2`. Nil when it leaves the folder.
    public static func url(projectID: UUID, slug: String, address: String, current: URL? = nil) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current, parse(current)?.projectID == projectID, parse(current)?.slug == slug,
           text.hasPrefix("#") || text.hasPrefix("?"),
           var components = URLComponents(url: current, resolvingAgainstBaseURL: false) {
            if text.hasPrefix("#") {
                components.fragment = String(text.dropFirst())
            } else {
                let rest = text.dropFirst()
                let parts = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                components.percentEncodedQuery = String(parts[0])
                components.fragment = parts.count > 1 ? String(parts[1]) : nil
            }
            return components.url
        }
        var rest = Substring(text)
        var fragment: String?
        var query: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = rest[..<hash]
        }
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: mark)...])
            rest = rest[..<mark]
        }
        let parts = rest.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        guard !parts.contains(".."), !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        guard var components = url(projectID: projectID, slug: slug, path: parts.isEmpty ? ArtifactCatalog.pageFile : parts.joined(separator: "/"))
            .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return nil }
        if rest.hasSuffix("/"), !parts.isEmpty { components.path += "/" }
        if let query { components.percentEncodedQuery = query }
        components.fragment = fragment
        return components.url
    }

    /// What the address bar shows for a URL of the artifact: the path inside its folder from `/`,
    /// with the query and fragment (`/reports/q3.html#top`); the page itself is `/`.
    public static func address(of url: URL) -> String? {
        guard let link = parse(url) else { return nil }
        var text = "/" + (link.path == ArtifactCatalog.pageFile ? "" : link.path)
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if url.path.hasSuffix("/"), !link.path.isEmpty { text += "/" }
            if let query = components.percentEncodedQuery { text += "?" + query }
            if let fragment = components.fragment { text += "#" + fragment }
        }
        return text
    }

    /// Whether two URLs are the same artifact (the page and its other files belong together).
    public static func sameArtifact(_ a: URL, _ b: URL) -> Bool {
        guard let left = parse(a), let right = parse(b) else { return false }
        return left.projectID == right.projectID && left.slug == right.slug
    }
}

/// `WKURLSchemeHandler` for `orc-artifact://`: the files of one artifact's folder in the docs
/// folder, nothing else (no `..`, no hidden file, no symlink out of the folder). An empty path or
/// a folder is its `index.html`. Files are read off main.
public final class ArtifactScheme: NSObject, WKURLSchemeHandler {
    private let roots: DocsPageRoots
    private let queue = DispatchQueue(label: "orchestrator.artifacts.pages", qos: .userInitiated, attributes: .concurrent)
    private var running: Set<ObjectIdentifier> = []

    public init(roots: DocsPageRoots) {
        self.roots = roots
    }

    /// The file a URL names, when it is served. Reads the disk: off main.
    public static func file(for url: URL, roots: DocsPageRoots) -> Result<URL, DocsPageScheme.Reply> {
        func text(_ status: Int, _ message: String) -> DocsPageScheme.Reply {
            DocsPageScheme.Reply(status: status, mimeType: "text/plain; charset=utf-8", data: Data(message.utf8))
        }
        guard let link = ArtifactURL.parse(url), let root = roots.root(of: link.projectID) else {
            return .failure(text(404, "No such artifact."))
        }
        let folder = DocsPageResolver.canonical(ArtifactCatalog(docs: root.docs).folder(of: link.slug))
        var target = folder
        if !link.path.isEmpty {
            guard let parts = DocsPageResolver.components(of: link.path) else { return .failure(text(403, "Not served: \(link.path)")) }
            target = DocsPageResolver.canonical(parts.reduce(folder) { $0.appendingPathComponent($1) })
        }
        guard target == folder || DocsPageResolver.isInside(target, folder),
              !target.pathComponents.dropFirst(folder.pathComponents.count).contains(where: { $0.hasPrefix(".") }) else {
            return .failure(text(403, "Not served: \(link.path)"))
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue {
            target = target.appendingPathComponent(ArtifactCatalog.pageFile)
        }
        // An app's own routes (`history.pushState` to /orders): a path with no file and no
        // extension is the page, as static hosts do, so a reload or a typed route lands in the app.
        if !FileManager.default.fileExists(atPath: target.path), !link.path.isEmpty, target.pathExtension.isEmpty {
            target = folder.appendingPathComponent(ArtifactCatalog.pageFile)
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            let missing = link.path.isEmpty ? ArtifactCatalog.pageFile : link.path
            return .failure(text(404, "Not found in artifacts/\(link.slug)/: \(missing)"))
        }
        return .success(target)
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let id = ObjectIdentifier(urlSchemeTask)
        running.insert(id)
        let roots = self.roots
        queue.async { [weak self] in
            let reply: DocsPageScheme.Reply
            switch Self.file(for: url, roots: roots) {
            case .failure(let refusal): reply = refusal
            case .success(let file):
                if let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
                    reply = DocsPageScheme.Reply(status: 200, mimeType: DocsPageResolver.mimeType(forExtension: file.pathExtension), data: data)
                } else {
                    reply = DocsPageScheme.Reply(status: 404, mimeType: "text/plain; charset=utf-8", data: Data("Not found.".utf8))
                }
            }
            DispatchQueue.main.async {
                guard let self, self.running.remove(id) != nil else { return }
                let headers = ["Content-Type": reply.mimeType, "Content-Length": String(reply.data.count), "Cache-Control": "no-store"]
                guard let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                    urlSchemeTask.didFailWithError(URLError(.badServerResponse))
                    return
                }
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(reply.data)
                urlSchemeTask.didFinish()
            }
        }
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        running.remove(ObjectIdentifier(urlSchemeTask))
    }
}

extension DocsPageScheme.Reply: Error {}
