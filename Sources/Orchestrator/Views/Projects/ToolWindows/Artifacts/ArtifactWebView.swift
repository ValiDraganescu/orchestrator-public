import AppKit
import OrchestratorProjectDocs
import SwiftUI
import WebKit

/// One artifact's page: served by `ArtifactScheme`, with `window.orc` (`ArtifactBridge`) reading
/// and writing its database. A write to the data (by the page, an agent, another view) is told to
/// the page (`orc.onChange`); a change to its files reloads the page that is open, never the
/// first one. Back, forward and the address are `ArtifactBrowser`'s. Links to the web open in the
/// browser; the page can't go anywhere else.
struct ArtifactWebView: NSViewRepresentable {
    let projectID: UUID
    let slug: String
    let roots: DocsPageRoots
    let browser: ArtifactBrowser
    /// Moves when a file of the artifact changed: the open page reloads.
    let fileKey: String

    func makeCoordinator() -> Coordinator { Coordinator(projectID: projectID, slug: slug) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        ArtifactBridge.install(on: configuration, roots: roots)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // Two-finger swipe goes back and forward through the artifact's pages.
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        // Pinch on the trackpad zooms (smart-magnify double-tap too); the zoom
        // is kept per artifact, so the panel, a window and a return all show it.
        webView.allowsMagnification = true
        if let zoom = ArtifactViewMemory.zoom(projectID: projectID, slug: slug) { webView.magnification = zoom }
        context.coordinator.webView = webView
        context.coordinator.fileKey = fileKey
        browser.attach(webView)
        // The page this artifact was on in the last view of it (another place, a window), else its index.
        let remembered = ArtifactViewMemory.url(projectID: projectID, slug: slug)
        context.coordinator.open(remembered ?? ArtifactURL.url(projectID: projectID, slug: slug))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.fileKey != fileKey {
            // The first fingerprint arrives after the first load: nothing changed yet.
            let first = coordinator.fileKey.isEmpty
            coordinator.fileKey = fileKey
            if !first { coordinator.reloadOpenPage() }
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        ArtifactViewMemory.save(zoom: webView.magnification, projectID: coordinator.projectID, slug: coordinator.slug)
        webView.stopLoading()
        ArtifactBridge.uninstall(from: webView.configuration)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let projectID: UUID
        let slug: String
        weak var webView: WKWebView?
        var fileKey = ""
        private var observer: NSObjectProtocol?

        init(projectID: UUID, slug: String) {
            self.projectID = projectID
            self.slug = slug
            super.init()
            observer = NotificationCenter.default.addObserver(forName: ArtifactDataStore.didChange, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, note.userInfo?["project"] as? UUID == self.projectID,
                          note.userInfo?["slug"] as? String == self.slug else { return }
                    let origin = note.userInfo?["origin"] as? String ?? "agent"
                    self.webView?.evaluateJavaScript(ArtifactBridge.changedScript(origin: origin))
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func open(_ url: URL?) {
            guard let webView, let url else { return }
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }

        /// The artifact's files changed: the page that is open (its route, query and fragment
        /// kept) loads again in its place in the history. Before 2026-12-10 this loaded
        /// `index.html`, so an app with its own pages fell back to its first one on every edit.
        func reloadOpenPage() {
            guard let webView else { return }
            if let current = webView.url, ArtifactURL.parse(current)?.slug == slug, ArtifactURL.parse(current)?.projectID == projectID {
                webView.reload()
            } else {
                open(ArtifactURL.url(projectID: projectID, slug: slug))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "data" || scheme == "blob" { return decisionHandler(.allow) }
            // Its own files: other pages of the same artifact, frames, a reload.
            if let page = ArtifactURL.url(projectID: projectID, slug: slug), ArtifactURL.sameArtifact(page, url) {
                return decisionHandler(.allow)
            }
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated { Self.openInBrowser(url) }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            // `target="_blank"` to a page of the artifact opens it here; the web goes to the browser.
            if let page = ArtifactURL.url(projectID: projectID, slug: slug), ArtifactURL.sameArtifact(page, url) {
                webView.load(URLRequest(url: url))
            } else {
                Self.openInBrowser(url)
            }
            return nil
        }

        private static func openInBrowser(_ url: URL) {
            guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
            NSWorkspace.shared.open(url)
        }
    }
}

/// Watches an artifact's files: `key` moves when one of them changes. Read off main whenever the
/// docs `revision` moves (any change under the docs folder), so an edit to a knowledge document
/// never reloads an artifact.
struct ArtifactFileKey: ViewModifier {
    let folder: URL
    let revision: Int
    @Binding var key: String

    func body(content: Content) -> some View {
        content.task(id: "\(folder.path)#\(revision)") {
            let folder = self.folder
            let fresh = await Task.detached(priority: .utility) { ArtifactCatalog.fingerprint(of: folder).key }.value
            if fresh != key { key = fresh }
        }
    }
}
