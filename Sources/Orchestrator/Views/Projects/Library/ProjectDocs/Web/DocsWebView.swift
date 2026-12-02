import OrchestratorProjectDocs
import SwiftUI

/// A docs HTML page (a design screen, how it works) by its `orc-docs` URL.
///
/// - `contentWidth`: the width the page is laid out at (1440 / 1280 / 390); wider than the pane,
///   it scrolls sideways. nil fills the pane. No window is ever resized.
/// - `theme`: the app's colours, or light / dark pinned (`data-theme` on `<html>`).
/// - `revision`: reloads the page when it changes (`ProjectDocsStore.revision(of:)`), keeping the scroll offset.
/// - `anchor`: the element id to scroll to, on load and whenever it changes.
/// - `onOpen`: a link to another docs file. Web links open in the browser.
/// - `onMessage`: what the page posts to `window.webkit.messageHandlers.orcDocs`.
/// - `userScripts`: injected into every page loaded.
struct DocsWebView: View {
    let url: URL
    var contentWidth: CGFloat? = nil
    var theme: DocsTheme = .system
    var revision: Int = 0
    var anchor: String? = nil
    var userScripts: [DocsUserScript] = []
    var controller: DocsWebController? = nil
    var onOpen: (DocsLink) -> Void = { _ in }
    var onMessage: ((DocsWebMessage) -> Void)? = nil
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        DocsWebFrame(contentWidth: contentWidth) {
            DocsWebSurface(content: .url(url), theme: theme, revision: revision, anchor: anchor, userScripts: userScripts,
                           roots: store.pageRoots, controller: controller, onOpen: onOpen, onMessage: onMessage)
        }
    }
}

/// Lays a web view out at a fixed width inside a sideways scroll view, or at the pane's width.
/// One structure for both, so switching widths keeps the web view (and its scroll offset).
struct DocsWebFrame<Content: View>: View {
    let contentWidth: CGFloat?
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                content()
                    .frame(width: contentWidth ?? proxy.size.width, height: proxy.size.height)
                    .frame(minWidth: proxy.size.width)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}
