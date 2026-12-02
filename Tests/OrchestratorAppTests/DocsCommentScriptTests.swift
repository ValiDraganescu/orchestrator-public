import OrchestratorProjectDocs
import WebKit
import XCTest
@testable import Orchestrator

/// The comments layer's script, run in a real `WKWebView`: the anchors it produces (the Node
/// app's, field for field), how it finds them again, and the composer's messages.
@MainActor
final class DocsCommentScriptTests: XCTestCase {
    private static let markdown = """
    # Decisions

    Intro paragraph.

    ## D4: Retries are `capped`

    Choice: T0 measures four facts before any dependent task: scrypt CPU time and memory at the D9 setting on a deployed Worker; HIBP range-call latency from a Worker; that a private, no-store member page is never cached at the edge, and more words after the two hundredth character.

    - First item
    - Second item

    | State | Task |
    |---|---|
    | Done | **T1** Shared types |

    ### A sub heading

    Under the sub heading.
    """

    private static let screen = """
    <!doctype html><html><head><meta charset="utf-8"></head><body>
    <header id="toolbar"><button>Cancel</button><button>Save   changes</button></header>
    <main><section><div class="card"><span>Visitors</span><strong>1,204</strong></div><div class="card"><img src="x.png" alt=""></div></section></main>
    </body></html>
    """

    private let decisions = CommentPageContext(kind: .markdown, tab: "decisions", label: "Decisions")
    private let design = CommentPageContext(kind: .screen, tab: "design", label: "Design", screen: "design/01-cms-analytics_overview.html")

    func testMarkdownAnchorsAreTheNodeAppsFieldForField() async throws {
        let page = try await Page(html: DocsMarkdownPage.html(markdown: Self.markdown), context: decisions)

        let paragraph = try await page.anchor("document.querySelectorAll('.md p')[1]")
        let text = String(Self.markdown.components(separatedBy: "\n")[6].prefix(200))
        XCTAssertEqual(paragraph, [
            "tab": "decisions",
            "label": "Decisions › D4: Retries are capped › \"Choice: T0 measures four facts before a…\"",
            "heading": "d4",
            "text": text,
        ])

        let heading = try await page.anchor("document.getElementById('d4')")
        XCTAssertEqual(heading, ["tab": "decisions", "label": "Decisions › D4: Retries are capped", "heading": "d4", "text": "D4: Retries are capped"])

        let intro = try await page.anchor("document.querySelector('.md p')")
        XCTAssertEqual(intro, ["tab": "decisions", "label": "Decisions › Decisions › \"Intro paragraph.\"", "heading": "decisions", "text": "Intro paragraph."])

        let row = try await page.anchor("document.querySelector('.md tbody tr') || document.querySelectorAll('.md tr')[1]")
        XCTAssertEqual(row["text"], "Done T1 Shared types", "a row's cells are a space apart")
        XCTAssertEqual(row["label"], "Decisions › D4: Retries are capped › \"Done T1 Shared types\"")

        let item = try await page.anchor("document.querySelectorAll('.md li')[1]")
        XCTAssertEqual(item["text"], "Second item")
        let under = try await page.anchor("document.querySelectorAll('.md p')[2]")
        XCTAssertEqual(under["heading"], "a-sub-heading")
        XCTAssertEqual(under["label"], "Decisions › A sub heading › \"Under the sub heading.\"")
    }

    func testAnAnchorTheNodeAppWroteIsFoundAgain() async throws {
        let page = try await Page(html: DocsMarkdownPage.html(markdown: Self.markdown), context: decisions)
        // As in a real comments.json: the first 200 characters of the paragraph.
        let text = String(Self.markdown.components(separatedBy: "\n")[6].prefix(200))
        let found = await page.js("(function(){var e=__orcComments.find({tab:'decisions',heading:'d4',text:\(Self.quote(text))}); return e ? e.tagName + ':' + e.textContent.slice(0,6) : '';})()") as? String
        XCTAssertEqual(found, "P:Choice")
        let row = await page.js("(function(){var e=__orcComments.find({tab:'decisions',heading:'d4',text:'Done T1 Shared types'}); return e ? e.tagName : '';})()") as? String
        XCTAssertEqual(row, "TR")
        let otherTab = await page.js("__orcComments.find({tab:'security',text:'Intro paragraph.'}) === null") as? Bool
        XCTAssertEqual(otherTab, true, "a comment on another tab is not on this page")
        let gone = await page.js("__orcComments.find({tab:'decisions',text:'Rewritten since.'}) === null") as? Bool
        XCTAssertEqual(gone, true)
        let heading = await page.js("__orcComments.find({tab:'decisions',heading:'d4',text:'Rewritten since.'}).id") as? String
        XCTAssertEqual(heading, "d4", "text that was rewritten since falls back to the heading it sat under")
        let exact = await page.js("__orcComments.findExact({tab:'decisions',heading:'d4',text:'Rewritten since.'}) === null") as? Bool
        XCTAssertEqual(exact, true)
    }

    func testDesignScreenAnchorsCarryTheScreenAndASelector() async throws {
        let page = try await Page(html: Self.screen, context: design)
        let button = try await page.anchor("document.querySelectorAll('button')[1]")
        XCTAssertEqual(button, [
            "tab": "design",
            "label": "Design › cms analytics overview › \"Save changes\"",
            "screen": "design/01-cms-analytics_overview.html",
            "selector": "#toolbar > button:nth-of-type(2)",
            "text": "Save changes",
        ])
        let image = try await page.anchor("document.querySelector('img')")
        XCTAssertEqual(image["label"], "Design › cms analytics overview › <img>")
        XCTAssertEqual(image["selector"], "main > section > div:nth-of-type(2) > img")
        XCTAssertEqual(image["text"], "")

        let bySelector = await page.js("__orcComments.find({tab:'design',screen:'design/01-cms-analytics_overview.html',selector:'#toolbar > button:nth-of-type(2)',text:'Save changes'}).textContent") as? String
        XCTAssertEqual(bySelector, "Save   changes")
        let byText = await page.js("__orcComments.find({tab:'design',screen:'design/01-cms-analytics_overview.html',selector:'#gone > b',text:'1,204'}).tagName") as? String
        XCTAssertEqual(byText, "STRONG", "a selector that no longer matches falls back to the text")
        let otherScreen = await page.js("__orcComments.find({tab:'design',screen:'design/02-other.html',selector:'#toolbar',text:''}) === null") as? Bool
        XCTAssertEqual(otherScreen, true)
    }

    func testHowItWorksPicksTheBlockUnderThePointer() async throws {
        let html = "<!doctype html><html><body><main><h2 id='flow'>Flow</h2><p>A <b id='bold'>bold</b> step.</p><svg id='fig'><g><rect id='node' width='4' height='4'></rect></g></svg></main></body></html>"
        let page = try await Page(html: html, context: CommentPageContext(kind: .page, tab: "how", label: "How it works"))
        _ = await page.js("__orcComments.sync({mode:true,comments:[],flash:null})")
        _ = await page.js("document.getElementById('bold').dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:20,clientY:20}))")
        _ = await page.js("(function(){var s=__orcComments.shadow; s.querySelector('textarea').value='On the paragraph'; s.querySelector('button.primary').click();})()")
        let saved = try XCTUnwrap(page.messages.last { $0["type"] as? String == "comment.save" })
        let anchor = DocsCommentScript.anchor(from: saved["anchor"])
        XCTAssertEqual(anchor, CommentAnchor(tab: "how", label: "How it works › \"A bold step.\"", heading: nil, text: "A bold step.", screen: "", selector: "main > p"))
        // Outside a text block: the element itself, as in the Node app.
        _ = await page.js("__orcComments.closeBox(); document.getElementById('node').dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:5,clientY:5}))")
        _ = await page.js("(function(){var s=__orcComments.shadow; s.querySelector('textarea').value='On the node'; s.querySelector('button.primary').click();})()")
        let second = try XCTUnwrap(page.messages.last { $0["type"] as? String == "comment.save" })
        XCTAssertEqual(DocsCommentScript.anchor(from: second["anchor"]).selector, "#node")
    }

    func testCommentModeOpensAComposerAndPostsTheComment() async throws {
        let page = try await Page(html: DocsMarkdownPage.html(markdown: Self.markdown), context: decisions)
        XCTAssertEqual(page.messages.first?["type"] as? String, "comment.ready")

        // Off: a click is the page's own.
        _ = await page.js("document.querySelectorAll('.md li')[0].dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:40,clientY:40}))")
        let closed = await page.js("__orcComments.boxOpen()") as? Bool
        XCTAssertEqual(closed, false)

        _ = await page.js("__orcComments.sync({mode:true,comments:[],flash:null})")
        _ = await page.js("document.querySelectorAll('.md li')[0].dispatchEvent(new MouseEvent('mousemove',{bubbles:true,clientX:40,clientY:40}))")
        let outlined = await page.js("document.querySelectorAll('.md li')[0].classList.contains('fm-hover')") as? Bool
        XCTAssertEqual(outlined, true, "the element under the pointer is outlined")
        let prevented = await page.js("!document.querySelectorAll('.md li')[0].dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:40,clientY:40}))") as? Bool
        XCTAssertEqual(prevented, true, "in comment mode the click never reaches the page")
        let open = await page.js("__orcComments.boxOpen()") as? Bool
        XCTAssertEqual(open, true)
        XCTAssertEqual(page.messages.last?["type"] as? String, "comment.box")
        XCTAssertEqual(page.messages.last?["open"] as? Bool, true)
        let where_ = await page.js("__orcComments.shadow.querySelector('.where').textContent") as? String
        XCTAssertEqual(where_, "Decisions › D4: Retries are capped › \"First item\"")

        // Nothing typed: nothing sent.
        _ = await page.js("__orcComments.shadow.querySelector('button.primary').click()")
        XCTAssertNil(page.messages.first { $0["type"] as? String == "comment.save" })
        _ = await page.js("(function(){var s=__orcComments.shadow; s.querySelector('textarea').value='Why two?'; s.querySelector('button.primary').click();})()")
        let saved = try XCTUnwrap(page.messages.last { $0["type"] as? String == "comment.save" })
        XCTAssertEqual(saved["body"] as? String, "Why two?")
        XCTAssertEqual(DocsCommentScript.anchor(from: saved["anchor"]),
                       CommentAnchor(tab: "decisions", label: "Decisions › D4: Retries are capped › \"First item\"", heading: "d4", text: "First item"))

        // A refusal stays in the composer; a save closes it.
        _ = await page.js(DocsCommentScript.saved(false, message: "The comment is longer than 4000 characters."))
        let refusal = await page.js("__orcComments.shadow.querySelector('.where').textContent") as? String
        XCTAssertEqual(refusal, "The comment is longer than 4000 characters.")
        _ = await page.js(DocsCommentScript.saved(true))
        let after = await page.js("__orcComments.boxOpen()") as? Bool
        XCTAssertEqual(after, false)
        XCTAssertEqual(page.messages.last?["open"] as? Bool, false)
    }

    func testOpenCommentsAreMarkedAndAClickedOneIsFlashed() async throws {
        let page = try await Page(html: DocsMarkdownPage.html(markdown: Self.markdown), context: decisions)
        let comments = [
            Self.comment("c1", CommentAnchor(tab: "decisions", heading: "d4", text: "First item")),
            Self.comment("c2", CommentAnchor(tab: "decisions", heading: "d4", text: "First item")),
            Self.comment("c3", CommentAnchor(tab: "decisions", heading: "a-sub-heading", text: "Rewritten since the comment.")),
            Self.comment("c4", CommentAnchor(tab: "decisions", heading: "d4", text: "Second item"), open: false),
            Self.comment("c5", CommentAnchor(tab: "security", text: "Intro paragraph.")),
        ]
        let first = await page.js(DocsCommentScript.sync(mode: false, comments: comments, flash: "c1")) as? [String: Any]
        XCTAssertEqual(first?["flashed"] as? Bool, true)
        XCTAssertEqual(first?["marked"] as? Int, 2, "two comments on one element share a marker; resolved and other tabs have none")
        let marks = await page.js("__orcComments.marks()") as? [String]
        XCTAssertEqual(marks, ["c1,c2", "c3"], "c3's text is gone: its heading carries the marker")
        let classes = await page.js("document.querySelectorAll('.md li')[0].className") as? String
        // Both classes; which was added first depends on when the page laid out.
        XCTAssertEqual(Set((classes ?? "").split(separator: " ").map(String.init)), ["fm-c", "fm-flash"])

        // The marker opens its comment in the panel.
        _ = await page.js("__orcComments.shadow.querySelector('.m').click()")
        XCTAssertEqual(page.messages.last?["type"] as? String, "comment.open")
        XCTAssertEqual(page.messages.last?["id"] as? String, "c1")

        let rewritten = await page.js(DocsCommentScript.sync(mode: false, comments: comments, flash: "c3")) as? [String: Any]
        XCTAssertEqual(rewritten?["flashed"] as? Bool, true, "what it pointed at is gone: its heading is flashed")
        let headingFlashed = await page.js("document.getElementById('a-sub-heading').classList.contains('fm-flash')") as? Bool
        XCTAssertEqual(headingFlashed, true)
        let elsewhere = await page.js(DocsCommentScript.sync(mode: false, comments: comments, flash: "c5")) as? [String: Any]
        XCTAssertEqual(elsewhere?["here"] as? Bool, false)

        // An agent resolved c1 and c2: the marker goes.
        let none = await page.js(DocsCommentScript.sync(mode: false, comments: [], flash: nil)) as? [String: Any]
        XCTAssertEqual(none?["marked"] as? Int, 0)
        let cleared = await page.js("document.querySelectorAll('.fm-c').length") as? Int
        XCTAssertEqual(cleared, 0)
    }

    // MARK: Helpers

    private static func quote(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data()
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// A comment as `comments.json` holds it, read back through the store.
    private static func comment(_ id: String, _ anchor: CommentAnchor, open: Bool = true) -> DocComment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("comment-script-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("features/x", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let number = Int(id.dropFirst()) ?? 1
        let seed = number > 1 ? "{\"comments\":[{\"id\":\"c\(number - 1)\",\"at\":\"\",\"author\":\"you\",\"anchor\":{},\"body\":\"x\",\"status\":\"open\",\"replies\":[]}]}" : "{\"comments\":[]}"
        try? seed.write(to: folder.appendingPathComponent("comments.json"), atomically: true, encoding: .utf8)
        let store = CommentStore(docs: root)
        let added = try! store.add(feature: "x", anchor: anchor, body: "body")
        return open ? added : try! store.resolve(feature: "x", id: added.id)
    }
}

/// A web view with the comments script installed, and what the page posted.
@MainActor
private final class Page: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private let webView: WKWebView
    private(set) var messages: [[String: Any]] = []
    private var loaded: CheckedContinuation<Void, Never>?

    init(html: String, context: CommentPageContext) async throws {
        let configuration = WKWebViewConfiguration()
        let script = DocsCommentScript.script(context)
        configuration.userContentController.addUserScript(WKUserScript(source: script.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: DocsWebMessage.handlerName)
        webView.navigationDelegate = self
        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: URL(string: "about:blank"))
        }
        // The ready message crosses processes after the load.
        let deadline = Date().addingTimeInterval(5)
        while messages.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { messages.append(body) }
    }

    /// Runs JavaScript, then lets the page's posted messages arrive.
    func js(_ script: String) async -> Any? {
        let value: Any? = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error { XCTFail("\(error) in: \(script.prefix(160))") }
                continuation.resume(returning: value)
            }
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        return value
    }

    func anchor(_ element: String) async throws -> [String: String] {
        let value = await js("JSON.stringify(__orcComments.anchor(\(element)))") as? String
        let data = Data(try XCTUnwrap(value, "no anchor for \(element)").utf8)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: String])
    }
}
