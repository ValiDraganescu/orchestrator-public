import Foundation
import WebKit

/// `window.orc` in an artifact's page: how the page reads and writes its own database.
///
/// The page posts `{ op, … }` to `webkit.messageHandlers.orcArtifact`; the answer comes back as
/// the promise's value, or its rejection with SQLite's message. The project and the artifact come
/// from the URL of the page that posted (its main frame, an `orc-artifact` URL), never from the
/// message, so a page can only reach its own data. Every call runs off main (`ArtifactDataStore`).
///
/// - `query(name, params)`: a query of `queries.json`; reads on the read-only connection, writes
///   (`"write": true`) in a transaction.
/// - `select(sql, params)`: any SQL that only reads.
/// - `batch([{ name, params }, …])`: named writes in one transaction.
/// - `schema()`: tables, columns, migrations, queries.
/// - `onChange(fn)`: called after any write to this artifact's data (the page's own included,
///   from an agent, from another open view); also the `orc:change` event on `window`.
@MainActor
public final class ArtifactBridge: NSObject, WKScriptMessageHandlerWithReply {
    public static let handlerName = "orcArtifact"

    private let roots: DocsPageRoots
    private let store: ArtifactDataStore

    public init(roots: DocsPageRoots, store: ArtifactDataStore = .shared) {
        self.roots = roots
        self.store = store
    }

    /// Serves `orc-artifact://` and puts `window.orc` into every page of `configuration`.
    public static func install(on configuration: WKWebViewConfiguration, roots: DocsPageRoots, store: ArtifactDataStore = .shared) {
        configuration.setURLSchemeHandler(ArtifactScheme(roots: roots), forURLScheme: ArtifactURL.scheme)
        let scripts = configuration.userContentController
        scripts.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.addScriptMessageHandler(ArtifactBridge(roots: roots, store: store), contentWorld: .page, name: handlerName)
    }

    public static func uninstall(from configuration: WKWebViewConfiguration) {
        configuration.userContentController.removeScriptMessageHandler(forName: handlerName, contentWorld: .page)
    }

    /// Tells the page its data changed (`orc.onChange`, the `orc:change` event).
    public static func changedScript(origin: String) -> String {
        "window.orc && window.orc._changed({ origin: \(origin == "page" ? "'page'" : "'agent'") });"
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                      replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let url = message.frameInfo.request.url ?? message.webView?.url,
              let link = ArtifactURL.parse(url), let docs = roots.root(of: link.projectID)?.docs else {
            replyHandler(nil, "This page is not an artifact.")
            return
        }
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            replyHandler(nil, "orc: a call needs an `op`.")
            return
        }
        let request = Request(body: body)
        let store = self.store
        Task.detached(priority: .userInitiated) {
            do {
                let params = request.params
                let answer: [String: Any]
                switch op {
                case "query":
                    guard let name = request.name else { throw ArtifactError.badArgument("orc.query(name, params): `name` is missing") }
                    answer = try await store.query(project: link.projectID, docs: docs, slug: link.slug, name: name, params: params,
                                                   origin: "page")
                case "select":
                    guard let sql = request.sql else { throw ArtifactError.badArgument("orc.select(sql, params): `sql` is missing") }
                    answer = try await store.select(project: link.projectID, docs: docs, slug: link.slug, sql: sql, params: params,
                                                    maxRows: ArtifactDataStore.pageRowLimit)
                case "batch":
                    answer = try await store.batch(project: link.projectID, docs: docs, slug: link.slug, steps: request.steps, origin: "page")
                case "schema":
                    answer = try await store.schema(project: link.projectID, docs: docs, slug: link.slug)
                default:
                    throw ArtifactError.badArgument("orc: unknown call \(op)")
                }
                let reply = Reply(value: answer)
                await MainActor.run { replyHandler(reply.value, nil) }
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                await MainActor.run { replyHandler(nil, text) }
            }
        }
    }

    /// The posted message, as plain values (WebKit gives JSON-like Foundation objects).
    private struct Request: @unchecked Sendable {
        let name: String?
        let sql: String?
        let params: Any?
        let steps: [(name: String, params: Any?)]

        init(body: [String: Any]) {
            name = body["name"] as? String
            sql = body["sql"] as? String
            params = body["params"] is NSNull ? nil : body["params"]
            steps = (body["steps"] as? [[String: Any]] ?? []).compactMap { step in
                guard let name = step["name"] as? String else { return nil }
                return (name, step["params"] is NSNull ? nil : step["params"])
            }
        }
    }

    private struct Reply: @unchecked Sendable { let value: [String: Any] }

    /// Runs at document start in every artifact page.
    public static let script = """
    (function () {
      if (window.orc) { return; }
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.orcArtifact;
      const listeners = new Set();
      let pending = 0;
      let idle = [];
      function call(message) {
        if (!handler) { return Promise.reject(new Error('orc: this page is not open in Orchestrator')); }
        pending += 1;
        return handler.postMessage(message)
          .catch(function (e) { throw new Error(typeof e === 'string' ? e : (e && e.message) || String(e)); })
          .finally(function () {
            pending -= 1;
            if (pending === 0) { const waiting = idle; idle = []; waiting.forEach(function (r) { r(); }); }
          });
      }
      function params(value) { return value === undefined ? null : value; }
      window.orc = Object.freeze({
        query: function (name, values) { return call({ op: 'query', name: name, params: params(values) }); },
        select: function (sql, values) { return call({ op: 'select', sql: sql, params: params(values) }); },
        batch: function (steps) {
          return call({ op: 'batch', steps: (steps || []).map(function (s) { return { name: s.name, params: params(s.params) }; }) });
        },
        schema: function () { return call({ op: 'schema' }); },
        onChange: function (fn) { listeners.add(fn); return function () { listeners.delete(fn); }; },
        _changed: function (info) {
          listeners.forEach(function (fn) { try { fn(info); } catch (e) { console.error(e); } });
          window.dispatchEvent(new CustomEvent('orc:change', { detail: info }));
        },
        _settled: function () {
          return new Promise(function (resolve) {
            function check() { if (pending === 0) { resolve(); } else { idle.push(check); } }
            setTimeout(check, 50);
          });
        }
      });
    })();
    """
}
