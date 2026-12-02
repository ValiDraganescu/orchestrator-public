import AppKit
import WebKit

/// A script injected into every page a docs web view loads (the comments layer hooks in here).
struct DocsUserScript: Equatable {
    /// Stable name; a script whose `id` and `source` are unchanged is not reinstalled.
    let id: String
    let source: String
    /// At document end (the DOM is there) or at document start.
    var atDocumentEnd = true
}

/// What a page posted with `window.webkit.messageHandlers.orcDocs.postMessage(body)`.
struct DocsWebMessage {
    /// The handler every docs page can post to.
    static let handlerName = "orcDocs"

    /// The posted value: a dictionary, array, string, number or null, as WebKit bridges JSON.
    let body: Any

    /// `body` when the page posted an object.
    var dictionary: [String: Any]? { body as? [String: Any] }
    /// `body.type`, the convention for telling messages apart.
    var type: String? { dictionary?["type"] as? String }
}

/// Imperative access to one docs web view: pass it to `DocsWebView` / `DocsMarkdownView` and
/// call it from an action. Holds nothing while no view is mounted.
@MainActor
final class DocsWebController {
    fileprivate(set) weak var coordinator: DocsWebSurface.Coordinator?

    init() {}

    /// Scrolls to the element with this id (a heading's stable id). Before the page has
    /// loaded, the scroll happens when it does.
    func scrollTo(anchor: String) {
        coordinator?.scroll(to: anchor)
    }

    /// Runs JavaScript in the page.
    func evaluate(_ script: String, completion: ((Any?) -> Void)? = nil) {
        guard let webView = coordinator?.webView else {
            completion?(nil)
            return
        }
        webView.evaluateJavaScript(script) { value, _ in completion?(value) }
    }

    /// Reloads the page, keeping its scroll position.
    func reload() {
        coordinator?.reloadKeepingScroll()
    }

    /// Whether the page finished loading.
    var isLoaded: Bool { coordinator?.isLoaded ?? false }

    /// A picture of what the web view shows now (visual checks).
    func snapshot(completion: @escaping (NSImage?) -> Void) {
        guard let webView = coordinator?.webView else {
            completion(nil)
            return
        }
        webView.takeSnapshot(with: nil) { image, _ in completion(image) }
    }

    func attach(_ coordinator: DocsWebSurface.Coordinator) {
        self.coordinator = coordinator
    }
}
