import AppKit
import OrchestratorShared
import OrchestratorSyntax
import WebKit

/// Find in the rendered Markdown, as a browser does: the page's text in
/// reading order (a match may cross bold or a link, not a paragraph's
/// end), every match tinted with the CSS Custom Highlight API (the page's
/// DOM is never touched), the current one brighter and scrolled to the
/// middle, sideways inside a code block too. Typing a query starts at the
/// top of the view. The page re-renders as the editor beside it types;
/// the search re-runs after each render, staying on its match. Read-only.
@MainActor
final class MarkdownPageFinder: NSObject, FindEngine, WKScriptMessageHandler {
    weak var webView: WKWebView?
    weak var session: FindSession?
    private var loaded = false
    /// What the page has selected, kept current by the page.
    private var pageSelection: String?

    static let messageName = "orcFind"

    var isShowing: Bool { session?.isActive(self) ?? false }

    func pageLoaded() {
        loaded = true
        if isShowing, let matcher = session?.matcher { search(matcher, mode: .refresh) }
    }

    // MARK: FindEngine

    var canReplace: Bool { false }

    var selectionForFind: String? {
        guard let pageSelection, !pageSelection.isEmpty, pageSelection.count <= 1000,
              !pageSelection.contains(where: \.isNewline) else { return nil }
        return pageSelection
    }

    func search(_ matcher: TextMatcher?, mode: FindSearchMode) {
        guard let matcher else {
            evaluate("window.__findClear()")
            session?.report(index: 0, total: 0, capped: false)
            return
        }
        let query: [String: Any] = [
            "text": matcher.query.text, "caseSensitive": matcher.query.caseSensitive,
            "wholeWord": matcher.query.wholeWord, "regex": matcher.query.regex,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: query), let literal = String(data: data, encoding: .utf8) else { return }
        evaluate("window.__findRun(\(literal), '\(mode == .typing ? "typing" : "refresh")')")
    }

    func step(forward: Bool) {
        evaluate("window.__findStep(\(forward))")
    }

    func replaceCurrent(_ matcher: TextMatcher, with replacement: String) {}
    func replaceAll(_ matcher: TextMatcher, with replacement: String) {}

    func endFind() {
        evaluate("window.__findClear()", report: false)
    }

    func focusContent() {
        guard let webView else { return }
        webView.window?.makeFirstResponder(webView)
    }

    private func evaluate(_ script: String, report: Bool = true) {
        guard loaded, let webView else { return }
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard report else { return }
            MainActor.assumeIsolated { self?.handle(result) }
        }
    }

    private func handle(_ result: Any?) {
        guard isShowing, let result = result as? [String: Any] else { return }
        let total = (result["total"] as? NSNumber)?.intValue ?? 0
        let index = (result["index"] as? NSNumber)?.intValue ?? 0
        let capped = (result["capped"] as? NSNumber)?.boolValue ?? false
        session?.report(index: index, total: total, capped: capped)
    }

    // MARK: WKScriptMessageHandler

    /// The page re-rendered (and re-found), or its selection changed.
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any] else { return }
            if let selection = body["selection"] as? String {
                pageSelection = selection
            } else {
                handle(body)
            }
        }
    }

    // MARK: Page

    /// `__findRun(query, mode)`, `__findStep(forward)`, `__findClear()`,
    /// each returning `{ total, index, capped }`; `__set` re-finds after it
    /// swaps the content.
    static let script = #"""
        (function () {
          var S = { query: null, re: null, ranges: [], offsets: [], current: -1, capped: false };
          var BLOCKS = 'p,li,h1,h2,h3,h4,h5,h6,pre,blockquote,td,th,dt,dd,div,tr,table,ul,ol,figcaption,summary,details';
          var style = document.createElement('style');
          style.textContent = '::highlight(orc-find){background-color:rgba(229,179,64,0.33);}' +
            '::highlight(orc-find-current){background-color:rgba(250,158,51,0.85);color:#282c34;}';
          document.head.appendChild(style);

          function build(q) {
            var src = q.regex ? q.text : q.text.replace(/[.*+?^${}()|[\]\\\/]/g, '\\$&');
            function attempt(unicode) {
              var p = src;
              if (q.wholeWord) {
                p = unicode ? '(?<![\\p{L}\\p{N}_])(?:' + p + ')(?![\\p{L}\\p{N}_])' : '(?<!\\w)(?:' + p + ')(?!\\w)';
              }
              return new RegExp(p, 'gm' + (q.caseSensitive ? '' : 'i') + (unicode ? 'u' : ''));
            }
            try { return attempt(true); } catch (e) { try { return attempt(false); } catch (e2) { return null; } }
          }

          // The page's text, blocks a line apart, and where each text node starts in it.
          function collect() {
            var root = document.getElementById('c');
            var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
              acceptNode: function (n) {
                var p = n.parentElement;
                return p && !p.closest('script,style') ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
              }
            });
            var text = '', segs = [], last;
            for (var n = walker.nextNode(); n; n = walker.nextNode()) {
              var block = n.parentElement.closest(BLOCKS);
              if (segs.length && block !== last) text += '\n';
              last = block;
              segs.push({ node: n, start: text.length });
              text += n.data;
            }
            return { text: text, segs: segs };
          }

          // The text node holding `offset` (at its end for a range's end).
          function locate(segs, offset, isEnd) {
            var lo = 0, hi = segs.length - 1;
            while (lo < hi) {
              var mid = (lo + hi + 1) >> 1;
              var s = segs[mid].start;
              if (s < offset || (!isEnd && s === offset)) lo = mid; else hi = mid - 1;
            }
            var seg = segs[lo];
            return { node: seg.node, offset: Math.min(Math.max(0, offset - seg.start), seg.node.data.length) };
          }

          function paint() {
            if (!window.CSS || !CSS.highlights) return;
            CSS.highlights.delete('orc-find');
            CSS.highlights.delete('orc-find-current');
            if (!S.ranges.length) return;
            var others = S.current < 0 ? S.ranges : S.ranges.filter(function (_, i) { return i !== S.current; });
            if (others.length) CSS.highlights.set('orc-find', new Highlight(...others));
            if (S.current >= 0) CSS.highlights.set('orc-find-current', new Highlight(S.ranges[S.current]));
          }

          function reveal(r) {
            var pre = r.startContainer.parentElement && r.startContainer.parentElement.closest('pre');
            if (pre) {
              var rect = r.getBoundingClientRect(), box = pre.getBoundingClientRect();
              if (rect.left < box.left || rect.right > box.right) pre.scrollLeft += rect.left - box.left - box.width / 2;
            }
            var at = r.getBoundingClientRect();
            if (at.top < 40 || at.bottom > window.innerHeight - 24) window.scrollBy(0, at.top - window.innerHeight / 2);
          }

          // The first match at or below the top of the view.
          function firstVisible() {
            for (var i = 0; i < S.ranges.length; i++) {
              if (S.ranges[i].getBoundingClientRect().bottom >= 0) return i;
            }
            return 0;
          }

          function state() {
            return { total: S.ranges.length, index: S.current + 1, capped: S.capped };
          }

          window.__findRun = function (q, mode) {
            var previous = S.current >= 0 ? S.offsets[S.current] : null;
            S.query = q; S.re = build(q); S.ranges = []; S.offsets = []; S.current = -1; S.capped = false;
            if (S.re) {
              var all = collect(), m;
              while ((m = S.re.exec(all.text)) !== null) {
                if (!m[0].length) { S.re.lastIndex++; continue; }
                var start = locate(all.segs, m.index, false), end = locate(all.segs, m.index + m[0].length, true);
                var r = document.createRange();
                r.setStart(start.node, start.offset);
                r.setEnd(end.node, end.offset);
                S.ranges.push(r);
                S.offsets.push(m.index);
                if (S.ranges.length >= 10000) { S.capped = true; break; }
              }
            }
            if (mode === 'typing' && S.ranges.length) {
              S.current = firstVisible();
            } else if (previous !== null) {
              S.current = S.offsets.indexOf(previous);
            }
            paint();
            if (mode === 'typing' && S.current >= 0) reveal(S.ranges[S.current]);
            return state();
          };

          window.__findStep = function (forward) {
            var n = S.ranges.length;
            if (!n) return state();
            if (S.current < 0) {
              var first = firstVisible();
              S.current = forward ? first : (first + n - 1) % n;
            } else {
              S.current = (S.current + (forward ? 1 : n - 1)) % n;
            }
            paint();
            reveal(S.ranges[S.current]);
            return state();
          };

          window.__findClear = function () {
            S.query = null; S.re = null; S.ranges = []; S.offsets = []; S.current = -1;
            paint();
            return state();
          };

          // Re-rendered while finding: find again, keep the match, tell the app.
          var set = window.__set;
          window.__set = function (html) {
            set(html);
            if (!S.query) return;
            var result = window.__findRun(S.query, 'refresh');
            window.webkit.messageHandlers.orcFind.postMessage(result);
          };

          var timer = null;
          document.addEventListener('selectionchange', function () {
            clearTimeout(timer);
            timer = setTimeout(function () {
              var s = window.getSelection();
              window.webkit.messageHandlers.orcFind.postMessage({ selection: s ? s.toString() : '' });
            }, 120);
          });
        })();
        """#
}

/// Holds the finder weakly: a content controller retains its handlers,
/// and the web view retains the controller.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
