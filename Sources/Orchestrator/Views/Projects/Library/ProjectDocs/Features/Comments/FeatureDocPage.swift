import OrchestratorProjectDocs
import SwiftUI

/// One file of a feature on show, with the comments layer in it: a Markdown file, one thread
/// of `resolved-issues.md`, or an HTML page (how it works, a design screen).
struct FeatureDocPage: View {
    enum Source: Equatable {
        case markdownFile(URL)
        /// Markdown text standing for part of the file at `base`.
        case markdown(String, base: URL)
        case html(URL)

        var url: URL {
            switch self {
            case .markdownFile(let url), .html(let url): return url
            case .markdown(_, let base): return base
            }
        }
    }

    let source: Source
    let context: CommentPageContext
    @ObservedObject var model: FeaturesModel
    let revision: Int
    var contentWidth: CGFloat? = nil
    var theme: DocsTheme = .system
    @Environment(\.openDocsLink) private var openDocsLink
    @State private var controller = DocsWebController()
    /// The heading a followed link pointed at, taken from the navigation once.
    @State private var anchor: String?

    private var shownRevision: Int { model.heldRevision ?? revision }
    private var scripts: [DocsUserScript] { [DocsCommentScript.script(context)] }

    var body: some View {
        page
            .onAppear { takeAnchor() }
            .onChange(of: model.navigation.pendingAnchor) { _, pending in
                if pending != nil { takeAnchor() }
            }
            .onChange(of: model.navigation.commentMode) { _, _ in sync() }
            .onChange(of: model.comments) { _, _ in sync() }
            .onChange(of: model.focus) { _, _ in sync() }
    }

    @ViewBuilder
    private var page: some View {
        switch source {
        case .markdownFile(let url):
            DocsMarkdownView(url: url, revision: shownRevision, anchor: anchor, userScripts: scripts, controller: controller,
                             onOpen: { openDocsLink($0) }, onMessage: receive)
        case .markdown(let text, let base):
            DocsMarkdownView(markdown: text, base: base, revision: shownRevision, anchor: anchor, stripsFrontMatter: false,
                             userScripts: scripts, controller: controller, onOpen: { openDocsLink($0) }, onMessage: receive)
        case .html(let url):
            DocsWebView(url: url, contentWidth: contentWidth, theme: theme, revision: shownRevision, anchor: anchor,
                        userScripts: scripts, controller: controller, onOpen: { openDocsLink($0) }, onMessage: receive)
        }
    }

    private func takeAnchor() {
        if let pending = model.navigation.takeAnchor() { anchor = pending }
    }

    /// Hands the page the mode, the comments and the comment to flash.
    private func sync() {
        let focus = model.focus
        let script = DocsCommentScript.sync(mode: model.navigation.commentMode, comments: model.comments, flash: focus?.comment.id)
        controller.evaluate(script) { value in
            guard let focus, let result = value as? [String: Any], result["here"] as? Bool == true else { return }
            model.settleFocus(token: focus.token, found: result["flashed"] as? Bool == true)
        }
    }

    private func receive(_ message: DocsWebMessage) {
        switch message.type {
        case "comment.ready":
            sync()
        case "comment.box":
            model.composing(message.dictionary?["open"] as? Bool == true, revision: revision)
        case "comment.escape":
            model.navigation.commentMode = false
        case "comment.open":
            if let id = message.dictionary?["id"] as? String { model.open(comment: id) }
        case "comment.save":
            let anchor = DocsCommentScript.anchor(from: message.dictionary?["anchor"])
            let body = message.dictionary?["body"] as? String ?? ""
            Task {
                let saved = await model.addComment(anchor: anchor, body: body)
                controller.evaluate(DocsCommentScript.saved(saved, message: model.notice?.isError == true ? model.notice?.text ?? "" : ""))
            }
        default:
            break
        }
    }
}
