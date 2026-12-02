import OrchestratorProjectDocs
import SwiftUI

/// A docs Markdown file, or Markdown text standing for one, rendered by `MarkdownRenderer`
/// (`DocsMarkdownPage`) and loaded under the file's `orc-docs` URL, so relative images, inline
/// SVG and links to other docs resolve as on disk. Headings carry the ids the docs link to
/// (`file.md#d4`); scroll to one with `anchor` or `DocsWebController.scrollTo(anchor:)`.
///
/// Options are `DocsWebView`'s. The file is read and rendered off main, again on every `revision`.
struct DocsMarkdownView: View {
    private enum Source: Equatable {
        case file(URL)
        case text(String, base: URL)

        var base: URL {
            switch self {
            case .file(let url): return url
            case .text(_, let base): return base
            }
        }
    }

    private struct LoadKey: Equatable {
        let source: Source
        let revision: Int
        let stripsFrontMatter: Bool
    }

    private let source: Source
    var contentWidth: CGFloat? = nil
    var theme: DocsTheme = .system
    var revision: Int = 0
    var anchor: String? = nil
    /// Leaves a leading `---` front matter block out of the page.
    var stripsFrontMatter = true
    var userScripts: [DocsUserScript] = []
    var controller: DocsWebController? = nil
    var onOpen: (DocsLink) -> Void = { _ in }
    var onMessage: ((DocsWebMessage) -> Void)? = nil
    @EnvironmentObject private var store: ProjectDocsStore
    /// The rendered page and the file it was rendered for.
    @State private var page: (html: String, base: URL)?

    /// A Markdown file by its `orc-docs` URL.
    init(url: URL, contentWidth: CGFloat? = nil, theme: DocsTheme = .system, revision: Int = 0, anchor: String? = nil,
         stripsFrontMatter: Bool = true, userScripts: [DocsUserScript] = [], controller: DocsWebController? = nil,
         onOpen: @escaping (DocsLink) -> Void = { _ in }, onMessage: ((DocsWebMessage) -> Void)? = nil) {
        self.source = .file(url)
        self.contentWidth = contentWidth
        self.theme = theme
        self.revision = revision
        self.anchor = anchor
        self.stripsFrontMatter = stripsFrontMatter
        self.userScripts = userScripts
        self.controller = controller
        self.onOpen = onOpen
        self.onMessage = onMessage
    }

    /// Markdown text (one thread of `resolved-issues.md`, a document's body); `base` is the
    /// `orc-docs` URL of the file it comes from, which its relative links resolve against.
    init(markdown: String, base: URL, contentWidth: CGFloat? = nil, theme: DocsTheme = .system, revision: Int = 0,
         anchor: String? = nil, stripsFrontMatter: Bool = true, userScripts: [DocsUserScript] = [],
         controller: DocsWebController? = nil, onOpen: @escaping (DocsLink) -> Void = { _ in },
         onMessage: ((DocsWebMessage) -> Void)? = nil) {
        self.source = .text(markdown, base: base)
        self.contentWidth = contentWidth
        self.theme = theme
        self.revision = revision
        self.anchor = anchor
        self.stripsFrontMatter = stripsFrontMatter
        self.userScripts = userScripts
        self.controller = controller
        self.onOpen = onOpen
        self.onMessage = onMessage
    }

    var body: some View {
        DocsWebFrame(contentWidth: contentWidth) {
            if let page {
                DocsWebSurface(content: .html(page.html, base: page.base), theme: theme, revision: revision, anchor: anchor,
                               userScripts: userScripts, roots: store.pageRoots, controller: controller, onOpen: onOpen,
                               onMessage: onMessage)
            } else {
                Color.clear
            }
        }
        .task(id: LoadKey(source: source, revision: revision, stripsFrontMatter: stripsFrontMatter)) {
            let source = self.source
            let strips = stripsFrontMatter
            let roots = store.pageRoots
            let html = await Task.detached(priority: .userInitiated) { () -> String in
                switch source {
                case .text(let markdown, _):
                    return DocsMarkdownPage.html(markdown: markdown, stripsFrontMatter: strips)
                case .file(let url):
                    guard let file = roots.file(for: url), let text = try? String(contentsOf: file, encoding: .utf8) else {
                        let name = DocsPageURL.parse(url)?.path ?? url.lastPathComponent
                        return DocsMarkdownPage.notice("\(name) is not there yet.")
                    }
                    return DocsMarkdownPage.html(markdown: text, stripsFrontMatter: strips)
                }
            }.value
            guard !Task.isCancelled else { return }
            if page?.html != html || page?.base != source.base { page = (html, source.base) }
        }
    }
}
