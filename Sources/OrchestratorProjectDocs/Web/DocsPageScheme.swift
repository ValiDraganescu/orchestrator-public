import Foundation
import WebKit

/// The projects whose pages can be served, by id. Written by `ProjectDocsStore` on main, read by
/// the page server off main.
public final class DocsPageRoots: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [UUID: DocsPageRoot] = [:]

    public init() {}

    public func root(of projectID: UUID) -> DocsPageRoot? {
        lock.lock(); defer { lock.unlock() }
        return roots[projectID]
    }

    public func set(_ root: DocsPageRoot?, for projectID: UUID) {
        lock.lock(); defer { lock.unlock() }
        roots[projectID] = root
    }

    /// The file an `orc-docs` URL names, when the page server would serve it. Reads the
    /// profile: call it off main.
    public func file(for url: URL) -> URL? {
        guard let link = DocsPageURL.parse(url), let root = root(of: link.projectID) else { return nil }
        switch DocsPageResolver.resolve(path: link.path, root: root, profile: DocsProfile.load(docs: root.docs)) {
        case .file(let file): return file
        case .bundled(let name): return DocsPageResolver.bundledURL(name)
        case .denied, .missing: return nil
        }
    }
}

/// `WKURLSchemeHandler` for `orc-docs://<project id>/<path relative to the main checkout>`.
/// Serves what `DocsPageResolver` allows and nothing else; files are read off main.
public final class DocsPageScheme: NSObject, WKURLSchemeHandler {
    public struct Reply: Sendable {
        public var status: Int
        public var mimeType: String
        public var data: Data
    }

    private let roots: DocsPageRoots
    private let queue = DispatchQueue(label: "orchestrator.project-docs.pages", qos: .userInitiated, attributes: .concurrent)
    /// The tasks WebKit has not stopped; touched on main only (WebKit calls the handler there).
    private var running: Set<ObjectIdentifier> = []

    public init(roots: DocsPageRoots) {
        self.roots = roots
    }

    /// The answer to one request. No WebKit; safe off main.
    public static func reply(to url: URL, roots: DocsPageRoots) -> Reply {
        func text(_ status: Int, _ message: String) -> Reply {
            Reply(status: status, mimeType: "text/plain; charset=utf-8", data: Data(message.utf8))
        }
        guard let link = DocsPageURL.parse(url), let root = roots.root(of: link.projectID) else {
            return text(404, "No such project docs.")
        }
        let profile = DocsProfile.load(docs: root.docs)
        let file: URL
        switch DocsPageResolver.resolve(path: link.path, root: root, profile: profile) {
        case .denied: return text(403, "Not served: \(link.path)")
        case .missing: return text(404, "Not found: \(link.path)")
        case .bundled(let name):
            guard let bundled = DocsPageResolver.bundledURL(name) else { return text(404, "Not found: \(name)") }
            file = bundled
        case .file(let url): file = url
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return text(404, "Not found: \(link.path)") }
        return Reply(status: 200, mimeType: DocsPageResolver.mimeType(forExtension: file.pathExtension), data: data)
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
            let reply = DocsPageScheme.reply(to: url, roots: roots)
            DispatchQueue.main.async {
                // A stopped task must not be answered (WebKit raises).
                guard let self, self.running.remove(id) != nil else { return }
                let headers = [
                    "Content-Type": reply.mimeType,
                    "Content-Length": String(reply.data.count),
                    "Cache-Control": "no-store",
                ]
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
