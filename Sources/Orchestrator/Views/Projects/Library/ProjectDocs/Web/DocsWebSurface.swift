import AppKit
import OrchestratorProjectDocs
import SwiftUI
import WebKit

/// What a docs web view shows.
enum DocsWebContent: Equatable {
    /// A page served by `DocsPageScheme`.
    case url(URL)
    /// HTML made here (rendered Markdown), with the file it stands for as its base.
    case html(String, base: URL)

    /// The `orc-docs` URL of the file on show.
    var documentURL: URL {
        switch self {
        case .url(let url): return url
        case .html(_, let base): return base
        }
    }
}

/// The `WKWebView` behind `DocsWebView` and `DocsMarkdownView`: pages come through
/// `DocsPageScheme`, links are handed to `onOpen`, the theme is `data-theme` on `<html>`.
struct DocsWebSurface: NSViewRepresentable {
    let content: DocsWebContent
    let theme: DocsTheme
    let revision: Int
    let anchor: String?
    let userScripts: [DocsUserScript]
    let roots: DocsPageRoots
    let controller: DocsWebController?
    let onOpen: (DocsLink) -> Void
    let onMessage: ((DocsWebMessage) -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(DocsPageScheme(roots: roots), forURLScheme: DocsPageURL.scheme)
        configuration.userContentController.add(WeakMessageHandler(context.coordinator), name: DocsWebMessage.handlerName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onOpen = onOpen
        coordinator.onMessage = onMessage
        controller?.attach(coordinator)

        let resolved: String = {
            switch theme {
            case .system: return colorScheme == .dark ? "dark" : "light"
            case .light, .dark: return theme.rawValue
            }
        }()
        // The system theme leaves the appearance to the window; a pinned one also pins
        // `prefers-color-scheme` and the form controls.
        let appearance: NSAppearance? = theme == .system ? nil : NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
        if webView.appearance?.name != appearance?.name { webView.appearance = appearance }

        let themeChanged = coordinator.theme != resolved
        if themeChanged || coordinator.userScripts != userScripts {
            coordinator.theme = resolved
            coordinator.userScripts = userScripts
            let scripts = webView.configuration.userContentController
            scripts.removeAllUserScripts()
            scripts.addUserScript(WKUserScript(source: Coordinator.themeScript(resolved), injectionTime: .atDocumentStart, forMainFrameOnly: false))
            for script in userScripts {
                scripts.addUserScript(WKUserScript(source: script.source, injectionTime: script.atDocumentEnd ? .atDocumentEnd : .atDocumentStart,
                                                   forMainFrameOnly: true))
            }
            if themeChanged, coordinator.content != nil { webView.evaluateJavaScript(Coordinator.themeScript(resolved)) }
        }

        if coordinator.content != content {
            let sameDocument = coordinator.content.map { DocsPageURL.sameDocument($0.documentURL, content.documentURL) } ?? false
            coordinator.content = content
            coordinator.revision = revision
            coordinator.anchor = anchor
            if sameDocument {
                coordinator.reloadKeepingScroll()
            } else {
                coordinator.pendingAnchor = anchor ?? content.documentURL.fragment
                coordinator.load()
            }
        } else if coordinator.revision != revision {
            coordinator.revision = revision
            // Rendered HTML is new content when its file changed; only a served page is re-fetched.
            if case .url = content { coordinator.reloadKeepingScroll() }
        }
        if coordinator.anchor != anchor {
            coordinator.anchor = anchor
            if let anchor { coordinator.scroll(to: anchor) }
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: DocsWebMessage.handlerName)
        webView.stopLoading()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        var content: DocsWebContent?
        var revision = 0
        var anchor: String?
        var theme = ""
        var userScripts: [DocsUserScript] = []
        var onOpen: (DocsLink) -> Void = { _ in }
        var onMessage: ((DocsWebMessage) -> Void)?
        private(set) var isLoaded = false
        /// The heading to scroll to once the page is in.
        var pendingAnchor: String?
        /// The scroll offset to put back once a reload is in.
        private var pendingScroll: (x: Double, y: Double)?
        /// Counts loads, so a late scroll read never restarts a newer one.
        private var generation = 0

        static func themeScript(_ theme: String) -> String {
            "document.documentElement.setAttribute('data-theme', '\(theme)');"
        }

        func load() {
            guard let webView, let content else { return }
            generation += 1
            isLoaded = false
            pendingScroll = nil
            switch content {
            case .url(let url): webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            case .html(let html, let base): webView.loadHTMLString(html, baseURL: base)
            }
        }

        /// Loads the content again and puts the scroll offset back.
        func reloadKeepingScroll() {
            guard let webView, content != nil else { return }
            guard isLoaded else {
                // Nothing to keep yet; the newest content wins.
                let anchor = pendingAnchor
                load()
                pendingAnchor = anchor
                return
            }
            generation += 1
            let expected = generation
            webView.evaluateJavaScript("[window.scrollX, window.scrollY]") { [weak self] value, _ in
                guard let self, self.generation == expected else { return }
                let offsets = (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                self.load()
                if offsets.count == 2 { self.pendingScroll = (offsets[0], offsets[1]) }
            }
        }

        func scroll(to anchor: String) {
            guard isLoaded, let webView else {
                pendingAnchor = anchor
                return
            }
            let quoted = Self.quote(anchor)
            webView.evaluateJavaScript("""
            (function () {
              var e = document.getElementById(\(quoted)) || document.getElementsByName(\(quoted))[0];
              if (e) { e.scrollIntoView({ block: 'start' }); }
              return !!e;
            })();
            """)
        }

        private static func quote(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
            return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
        }

        func receive(_ message: WKScriptMessage) {
            onMessage?(DocsWebMessage(body: message.body))
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            if let scroll = pendingScroll {
                pendingScroll = nil
                pendingAnchor = nil
                webView.evaluateJavaScript("window.scrollTo(\(scroll.x), \(scroll.y));")
            } else if let anchor = pendingAnchor {
                pendingAnchor = nil
                scroll(to: anchor)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            let scheme = url.scheme?.lowercased() ?? ""
            // A frame inside the page: only what the page server serves.
            if let frame = navigationAction.targetFrame, !frame.isMainFrame {
                return decisionHandler(scheme == DocsPageURL.scheme || scheme == "about" ? .allow : .cancel)
            }
            if scheme == "about" { return decisionHandler(.allow) }
            if scheme == DocsPageURL.scheme {
                // The page itself: its load, a reload, a jump to one of its headings.
                if let current = content?.documentURL, DocsPageURL.sameDocument(current, url) { return decisionHandler(.allow) }
                decisionHandler(.cancel)
                if let link = DocsPageURL.parse(url) { onOpen(link) }
                return
            }
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated { Self.openInBrowser(url) }
        }

        /// `target="_blank"` and `window.open`: never a second web view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            if let link = DocsPageURL.parse(url) { onOpen(link) } else { Self.openInBrowser(url) }
            return nil
        }

        private static func openInBrowser(_ url: URL) {
            guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    /// `WKUserContentController` keeps its handlers alive; this keeps the coordinator out of that cycle.
    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var coordinator: Coordinator?

        init(_ coordinator: Coordinator) {
            self.coordinator = coordinator
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            coordinator?.receive(message)
        }
    }
}
