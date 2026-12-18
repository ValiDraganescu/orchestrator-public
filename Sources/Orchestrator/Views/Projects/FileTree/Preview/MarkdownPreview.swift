import AppKit
import SwiftUI
import WebKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorSyntax
import OrchestratorUI

/// The file viewer's rendered Markdown. It loads one page and then swaps the
/// content in place as the text changes, so typing in the editor beside it
/// updates it live without losing its scroll. With `sync`, it follows the
/// editor: blocks carry their source line (`data-line`) and the page scrolls
/// to the block at the editor's top line, interpolating between blocks.
/// Links (`MarkdownLink`): web addresses open in the browser, `#heading`
/// scrolls the page, a relative file (`glossary.md#client`) opens in the
/// viewer at that heading. ⌘F finds in the page (`MarkdownPageFinder`).
/// Pictures load from disk through `LocalImageScheme`, relative to
/// `imageFolder` (default: the file's folder); a swap keeps the picture
/// elements already shown, so a live page never flickers them.
struct MarkdownPreview: NSViewRepresentable {
    let markdown: String
    var sync: PreviewScrollSync?
    var find: FindSession?
    /// The file the text is from: relative links resolve against its folder.
    var filePath: String? = nil
    /// Opens another file in the viewer; nil = file links go nowhere.
    var openFile: ((String) -> Void)? = nil
    /// The folder relative pictures load from; nil = the file's folder.
    var imageFolder: String? = nil
    /// Each local picture as a figure: the picture (double-click opens it), its alt text as the
    /// caption, its path with Copy / Reveal / Open. The Notes tab's screenshots.
    var imageActions = false
    /// Stay at the end of the page as content arrives (a note being recorded).
    var followsEnd = false
    /// Extra CSS for this page (`MarkdownRenderer.page(style:)`), read on the first load.
    var pageStyle = ""

    @Environment(\.textScale) private var textScale

    private var options: Coordinator.Options {
        Coordinator.Options(base: (imageFolder ?? filePath.map { ($0 as NSString).deletingLastPathComponent }).map(LocalImageScheme.baseURL(forFolder:)),
                            imageActions: imageActions, followsEnd: followsEnd, textScale: Double(textScale))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(WeakScriptMessageHandler(context.coordinator.finder), name: MarkdownPageFinder.messageName)
        configuration.userContentController.add(WeakScriptMessageHandler(context.coordinator), name: Coordinator.linkMessage)
        configuration.userContentController.add(WeakScriptMessageHandler(context.coordinator), name: Coordinator.imageMessage)
        configuration.setURLSchemeHandler(context.coordinator.images, forURLScheme: LocalImageScheme.scheme)
        let view = MarkdownPreviewWebView(frame: .zero, configuration: configuration)
        view.unregisterDraggedTypes()
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        context.coordinator.webView = view
        context.coordinator.finder.webView = view
        view.loadHTMLString(MarkdownRenderer.page(body: "<div id=\"c\"></div>", script: Self.script + MarkdownPageFinder.script + DocsMermaid.renderScript,
                                                   style: Self.figureStyle + DocsMermaid.style + pageStyle), baseURL: nil)
        context.coordinator.filePath = filePath
        context.coordinator.openFile = openFile
        context.coordinator.update(markdown, sync: sync, options: options)
        attach(find, to: view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.filePath = filePath
        context.coordinator.openFile = openFile
        context.coordinator.update(markdown, sync: sync, options: options)
        attach(find, to: view, context: context)
    }

    private func attach(_ find: FindSession?, to view: WKWebView, context: Context) {
        guard let find else { return }
        context.coordinator.finder.session = find
        find.register(context.coordinator.finder, for: .rendered)
        (view as? MarkdownPreviewWebView)?.findSession = find
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let linkMessage = "orcLink"
        static let imageMessage = "orcImage"

        /// How the page shows what it's given, besides the text.
        struct Options: Equatable {
            var base: String?
            var imageActions = false
            var followsEnd = false
            var textScale = 1.0
        }

        weak var webView: WKWebView?
        let images = LocalImageScheme()
        private var options = Options()
        let finder = MarkdownPageFinder()
        var filePath: String?
        var openFile: ((String) -> Void)?
        /// The heading to land on once the file a link opened renders.
        private var pendingAnchor: String?
        private var loaded = false
        private var markdown: String?
        private var pendingBody: String?
        private var renderTask: Task<Void, Never>?
        /// Mermaid's library has been evaluated in this page (only once a body has a diagram).
        private var mermaidLoaded = false
        private weak var sync: PreviewScrollSync?

        func update(_ markdown: String, sync: PreviewScrollSync?, options: Options = Options()) {
            if options != self.options {
                self.options = options
                applyOptions()
            }
            if sync !== self.sync {
                self.sync?.listener = nil
                self.sync = sync
                sync?.listener = { [weak self] line in self?.scroll(to: line) }
                if let sync { scroll(to: sync.line) }
            }
            guard markdown != self.markdown else { return }
            let first = self.markdown == nil
            self.markdown = markdown
            renderTask?.cancel()
            renderTask = Task { @MainActor [weak self] in
                // Coalesce a burst of keystrokes into one render.
                if !first { try? await Task.sleep(nanoseconds: 120_000_000) }
                guard let self, !Task.isCancelled else { return }
                self.push(MarkdownRenderer.renderBody(markdown, sourceLines: true))
            }
        }

        func detach() {
            renderTask?.cancel()
            sync?.listener = nil
        }

        private func push(_ body: String) {
            guard loaded, let webView else {
                pendingBody = body
                return
            }
            guard let data = try? JSONEncoder().encode(body), let literal = String(data: data, encoding: .utf8) else { return }
            // Scripts run in the order given, so the library is there before `__set` draws.
            if !mermaidLoaded, DocsMermaid.hasDiagram(body), let library = DocsMermaid.librarySource {
                mermaidLoaded = true
                webView.evaluateJavaScript(library + "\n;0")
            }
            webView.evaluateJavaScript("window.__set(\(literal))")
            if let anchor = pendingAnchor {
                pendingAnchor = nil
                scroll(toAnchor: anchor)
            }
        }

        /// Base, figures, following the end and text size, set before content so the first
        /// swap already loads its pictures from the right folder.
        private func applyOptions() {
            guard loaded, let webView else { return }
            let settings: [String: Any] = [
                "base": options.base ?? "", "figures": options.imageActions, "follow": options.followsEnd, "scale": options.textScale,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: settings), let literal = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.__options(\(literal))")
        }

        private func scroll(toAnchor anchor: String) {
            guard let webView, let data = try? JSONEncoder().encode(anchor), let literal = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.__anchor(\(literal))") { result, _ in
                if (result as? Bool) != true { NSSound.beep() }
            }
        }

        /// A click on a link in the page (the page cancels the navigation
        /// and sends the `href` as written).
        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any] else { return }
                if message.name == Self.imageMessage {
                    if let action = body["action"] as? String, let address = body["src"] as? String { image(action, address) }
                    return
                }
                guard let href = body["href"] as? String else { return }
                follow(href)
            }
        }

        /// A figure's button (or a double-click on its picture): `src` is the picture's address.
        private func image(_ action: String, _ address: String) {
            guard let url = URL(string: address), let path = LocalImageScheme.path(of: url) else { return }
            let file = URL(fileURLWithPath: path)
            switch action {
            case "copy":
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            case "reveal":
                NSWorkspace.shared.activateFileViewerSelecting([file])
            case "open":
                guard FileManager.default.fileExists(atPath: path) else { return NSSound.beep() }
                NSWorkspace.shared.open(file)
            default:
                break
            }
        }

        private func follow(_ href: String) {
            let directory = filePath.map { ($0 as NSString).deletingLastPathComponent }
            switch MarkdownLink.resolve(href, relativeTo: directory) {
            case .external(let url):
                NSWorkspace.shared.open(url)
            case .anchor(let anchor):
                scroll(toAnchor: anchor)
            case .file(let path, let anchor):
                if let filePath, (path as NSString).standardizingPath == (filePath as NSString).standardizingPath {
                    if let anchor { scroll(toAnchor: anchor) }
                    return
                }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return NSSound.beep() }
                if isDirectory.boolValue {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } else if let openFile {
                    pendingAnchor = anchor
                    openFile(path)
                } else {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
            case nil:
                NSSound.beep()
            }
        }

        private func scroll(to line: Double) {
            guard loaded, let webView else { return }
            webView.evaluateJavaScript("window.__line(\(line))")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            applyOptions()
            if let body = pendingBody {
                pendingBody = nil
                push(body)
            }
            if let sync { scroll(to: sync.line) }
            finder.pageLoaded()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // The page's click handler sends links to `follow`; anything that
            // still navigates opens only if it's a real web address.
            if action.navigationType == .linkActivated {
                if let url = action.request.url, case .external(let external)? = MarkdownLink.resolve(url.absoluteString, relativeTo: nil),
                   ["http", "https", "mailto"].contains(external.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(external)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    /// `__set` swaps the content, gives headings GitHub's ids and keeps
    /// following the last line; `__line` scrolls to a (fractional) source
    /// line; `__anchor` scrolls to a heading by id. Link clicks go to Swift.
    private static let script = """
        window.__last = null;
        window.__opts = { base: '', figures: false, follow: false, scale: 1 };
        window.__options = function (o) {
          window.__opts = o;
          var base = document.querySelector('base');
          if (o.base) {
            if (!base) { base = document.createElement('base'); document.head.appendChild(base); }
            base.href = o.base;
          } else if (base) { base.remove(); }
          document.body.style.fontSize = (14 * o.scale) + 'px';
          if (o.follow) window.__end();
        };
        window.__end = function () { window.scrollTo(0, document.documentElement.scrollHeight); };
        window.__figure = function (img) {
          if (!img.src.startsWith('\(LocalImageScheme.scheme):') || img.closest('figure.shot')) return;
          var path = decodeURIComponent(new URL(img.src).pathname);
          var fig = document.createElement('figure');
          fig.className = 'shot';
          var host = img.parentElement;
          var alone = host && host.tagName === 'P' && host.childNodes.length === 1;
          (alone ? host : img).replaceWith(fig);
          fig.appendChild(img);
          img.title = 'Double-click to open';
          var cap = img.getAttribute('alt');
          if (cap) { var c = document.createElement('figcaption'); c.textContent = cap; fig.appendChild(c); }
          var row = document.createElement('div');
          row.className = 'path';
          var p = document.createElement('span');
          p.className = 'p'; p.textContent = '\\u200E' + path + '\\u200E'; p.title = path;
          row.appendChild(p);
          [['copy', 'Copy Path', 'Copy the picture\\u2019s path'], ['reveal', 'Reveal', 'Reveal in Finder'], ['open', 'Open', 'Open in the default viewer']].forEach(function (b) {
            var button = document.createElement('button');
            button.type = 'button'; button.dataset.action = b[0]; button.textContent = b[1]; button.title = b[2];
            row.appendChild(button);
          });
          fig.appendChild(row);
        };
        document.addEventListener('click', function (e) {
          var b = e.target.closest && e.target.closest('figure.shot button[data-action]');
          if (!b) return;
          var img = b.closest('figure.shot').querySelector('img');
          window.webkit.messageHandlers.\(Coordinator.imageMessage).postMessage({ action: b.dataset.action, src: img.src });
        });
        document.addEventListener('dblclick', function (e) {
          if (!(e.target.tagName === 'IMG' && e.target.closest('figure.shot'))) return;
          window.webkit.messageHandlers.\(Coordinator.imageMessage).postMessage({ action: 'open', src: e.target.src });
        });
        document.addEventListener('dragstart', function (e) {
          var img = e.target;
          if (!(img && img.tagName === 'IMG' && img.closest('figure.shot'))) return;
          var path = decodeURIComponent(new URL(img.src).pathname);
          e.dataTransfer.setData('text/uri-list', 'file://' + encodeURI(path));
          e.dataTransfer.setData('text/plain', path);
        });
        document.addEventListener('load', function (e) {
          if (e.target.tagName === 'IMG' && window.__opts.follow) window.__end();
        }, true);
        document.addEventListener('error', function (e) {
          var f = e.target.tagName === 'IMG' && e.target.closest('figure.shot');
          if (f) f.classList.add('missing');
        }, true);
        window.__slug = function (text) {
          return text.trim().toLowerCase().replace(/[^\\p{L}\\p{N}\\s_-]/gu, '').replace(/\\s/g, '-');
        };
        window.__set = function (html) {
          var c = document.getElementById('c'), shown = {};
          c.querySelectorAll('img').forEach(function (i) { (shown[i.src] = shown[i.src] || []).push(i); });
          c.innerHTML = html;
          c.querySelectorAll('img').forEach(function (i) {
            var keep = shown[i.src] && shown[i.src].shift();
            if (keep && keep.getAttribute('alt') === i.getAttribute('alt')) i.replaceWith(keep);
          });
          if (window.__opts.figures) c.querySelectorAll('img').forEach(window.__figure);
          var seen = {};
          document.querySelectorAll('#c h1, #c h2, #c h3, #c h4, #c h5, #c h6').forEach(function (h) {
            if (h.id) return;
            var base = window.__slug(h.textContent), id = base, n = seen[base] || 0;
            if (n) id = base + '-' + n;
            seen[base] = n + 1;
            h.id = id;
          });
          if (window.__last !== null) window.__line(window.__last);
          if (window.__opts.follow) window.__end();
          if (window.__orcMermaid) window.__orcMermaid().then(function () {
            if (window.__last !== null) window.__line(window.__last);
            if (window.__opts.follow) window.__end();
          });
        };
        window.__anchor = function (name) {
          var el = document.getElementById(name) || document.getElementById(window.__slug(name)) || document.getElementsByName(name)[0];
          if (!el) return false;
          window.scrollTo(0, Math.max(0, el.getBoundingClientRect().top + window.scrollY - 12));
          return true;
        };
        document.addEventListener('click', function (e) {
          var a = e.target.closest && e.target.closest('a[href]');
          if (!a) return;
          e.preventDefault();
          window.webkit.messageHandlers.\(Coordinator.linkMessage).postMessage({ href: a.getAttribute('href') });
        }, true);
        window.__line = function (line) {
          window.__last = line;
          var blocks = document.querySelectorAll('[data-line]');
          if (!blocks.length) return;
          var prev = null, next = null;
          for (var i = 0; i < blocks.length; i++) {
            if (+blocks[i].dataset.line <= line) prev = blocks[i]; else { next = blocks[i]; break; }
          }
          var top = function (e) { return e.getBoundingClientRect().top + window.scrollY; };
          var y = 0;
          // Above the second block: the top of the page, margins and all.
          if (prev && !(prev === blocks[0] && (!next || line < +next.dataset.line))) {
            var from = +prev.dataset.line, fromY = top(prev);
            if (next) {
              var to = +next.dataset.line, toY = top(next);
              y = fromY + (toY - fromY) * (line - from) / (to - from);
            } else {
              y = fromY + (line - from) * 20;
            }
          }
          window.scrollTo(0, Math.max(0, y - 18));
        };
        """

    /// The figures `imageActions` makes.
    private static let figureStyle = """
        figure.shot { margin: 1.1em 0; }
        figure.shot img { display: block; max-width: 100%; max-height: 560px; width: auto; height: auto; border-radius: 10px;
          border: 1px solid var(--border); cursor: zoom-in; }
        figure.shot.missing img { display: none; }
        figure.shot.missing::before { content: 'Picture not found'; display: block; padding: 48px 16px; max-width: 480px; text-align: center;
          color: var(--muted); background: var(--code-bg); border-radius: 10px; }
        figure.shot figcaption { margin-top: 6px; font-size: 0.8em; font-weight: 500; color: var(--muted); }
        figure.shot .path { display: flex; align-items: center; gap: 6px; margin-top: 4px; font-size: 0.8em; }
        figure.shot .path .p { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; direction: rtl; text-align: left;
          font-family: 'SF Mono', Menlo, monospace; color: var(--muted); user-select: text; }
        figure.shot .path button { font: inherit; font-size: 0.95em; color: var(--fg); background: var(--code-bg); border: 1px solid var(--border);
          border-radius: 6px; padding: 2px 8px; cursor: pointer; }
        figure.shot .path button:hover { border-color: var(--muted); }
        """
}

/// The page's web view: ⌘F with the focus in it finds in the page.
///
/// It takes no drops. WKWebView registers for file drags, and AppKit picks a drop target by
/// frame, ignoring SwiftUI's `.opacity(0)` / `.allowsHitTesting(false)`: the Notes tab's
/// preview, in a hidden layer of the shared split view above Projects, took every file
/// dragged from Finder onto a terminal (2026-11-20).
private final class MarkdownPreviewWebView: WKWebView, FindPaneView {
    weak var findSession: FindSession?
    var findPane: FindSession.Pane { .rendered }

    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    override func performTextFinderAction(_ sender: Any?) {
        guard let findSession else { return super.performTextFinderAction(sender) }
        FindMenuAction.perform(sender, session: findSession, pane: findPane)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        findSession.map { FindMenuAction.perform(sender, session: $0, pane: findPane) }
    }
}
