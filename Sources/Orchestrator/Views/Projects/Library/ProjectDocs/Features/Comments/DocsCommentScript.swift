import Foundation
import OrchestratorProjectDocs

/// What a page is, for the comments layer injected into it.
struct CommentPageContext: Equatable {
    enum Kind: String {
        /// Rendered Markdown: headings, paragraphs, list items, table rows, quotes and code blocks.
        case markdown = "md"
        /// How it works: the same blocks, else the element under the pointer.
        case page
        /// A design screen: any element.
        case screen
    }

    let kind: Kind
    /// `FeatureTab.id`.
    let tab: String
    /// `FeatureTab.label`: the first part of an anchor's label.
    let label: String
    /// The design screen's file (`design/01-overview.html`); empty elsewhere.
    var screen = ""
}

/// The comments layer of a docs page: Comment mode (hover outlines, a click opens a composer
/// where it landed), markers on commented elements, and the flash that shows a comment's anchor.
///
/// The anchors are the Node app's (`anchorFromMd`, `anchorFromFrame`, `cssPath`, `findTarget`
/// in its `index.html`), field for field, so a `comments.json` written by either resolves in both.
///
/// The page posts to `orcDocs`: `comment.ready`, `comment.box { open }`,
/// `comment.save { anchor, body }`, `comment.escape`, `comment.open { id }`.
/// The app calls `window.__orcComments.sync({ mode, comments, flash })` and `.saved(ok, message)`.
enum DocsCommentScript {
    static let id = "orc-comments"

    static func script(_ context: CommentPageContext) -> DocsUserScript {
        let config: [String: Any] = ["kind": context.kind.rawValue, "tab": context.tab, "label": context.label, "screen": context.screen]
        return DocsUserScript(id: id, source: source.replacingOccurrences(of: "__CONFIG__", with: json(config)))
    }

    /// `__orcComments.sync(…)`: the mode, the feature's comments, and the comment to flash.
    static func sync(mode: Bool, comments: [DocComment], flash: String?) -> String {
        let list: [[String: Any]] = comments.map { comment in
            var anchor: [String: Any] = [:]
            let fields: [(String, String?)] = [
                ("tab", comment.anchor.tab), ("heading", comment.anchor.heading), ("text", comment.anchor.text),
                ("screen", comment.anchor.screen), ("selector", comment.anchor.selector),
            ]
            for (key, value) in fields {
                if let value { anchor[key] = value }
            }
            return ["id": comment.id, "open": comment.isOpen, "anchor": anchor]
        }
        let state: [String: Any] = ["mode": mode, "comments": list, "flash": flash ?? NSNull()]
        return "(window.__orcComments ? window.__orcComments.sync(\(json(state))) : null)"
    }

    static func saved(_ ok: Bool, message: String = "") -> String {
        "(window.__orcComments ? window.__orcComments.saved(\(ok), \(json(["m": message]))['m']) : null)"
    }

    /// The anchor a `comment.save` message carries. A field the page left out stays nil.
    static func anchor(from value: Any?) -> CommentAnchor {
        let fields = value as? [String: Any] ?? [:]
        return CommentAnchor(
            tab: fields["tab"] as? String, label: fields["label"] as? String, heading: fields["heading"] as? String,
            text: fields["text"] as? String, screen: fields["screen"] as? String, selector: fields["selector"] as? String
        )
    }

    private static func json(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data("{}".utf8)
        // U+2028 / U+2029 end a line in JavaScript source.
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    static let source = #"""
    (function () {
      if (window.__orcComments) return;
      var CFG = __CONFIG__;
      var MD = "h1, h2, h3, h4, p, li, tr, blockquote, pre";
      var PRIMARY = "var(--color-primary, #3e63dd)";
      var mode = false, comments = [], hovered = null, picked = null, box = null, marks = [], queued = false;

      function post(message) { try { window.webkit.messageHandlers.orcDocs.postMessage(message); } catch (e) {} }
      function norm(s) { return (s || "").replace(/\s+/g, " ").trim(); }
      function short(s, n) { var t = norm(s); return t.length > n ? t.slice(0, n - 1) + "…" : t; }
      function root() { return document.querySelector(".md") || document.body; }
      // A table row's text with a space between its cells, as the Node app's renderer gave it.
      function mdText(el) {
        if (el.tagName === "TR") return norm(Array.prototype.map.call(el.cells, function (c) { return c.textContent; }).join(" "));
        return norm(el.textContent);
      }
      function seenText(el) { return norm(el.innerText != null ? el.innerText : el.textContent); }

      // ---- anchors (the Node app's, field for field) ----
      function anchorFromMd(el) {
        var heads = Array.prototype.filter.call(root().querySelectorAll("h1, h2, h3, h4"), function (h) {
          return h === el || (h.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
        });
        var h = heads[heads.length - 1];
        var text = mdText(el).slice(0, 200);
        var label = [CFG.label, h && h !== el ? short(h.textContent, 50) : "", /^H\d$/.test(el.tagName) ? short(text, 50) : '"' + short(text, 40) + '"']
          .filter(Boolean).join(" › ");
        return { tab: CFG.tab, label: label, heading: h ? h.id || "" : "", text: text };
      }
      function cssPath(el) {
        var parts = [];
        for (var n = el; n && n.nodeType === 1 && n.tagName !== "BODY" && parts.length < 8; n = n.parentElement) {
          if (n.id) { parts.unshift("#" + CSS.escape(n.id)); break; }
          var same = Array.prototype.filter.call(n.parentElement ? n.parentElement.children : [], function (x) { return x.tagName === n.tagName; });
          parts.unshift(n.tagName.toLowerCase() + (same.length > 1 ? ":nth-of-type(" + (same.indexOf(n) + 1) + ")" : ""));
        }
        return parts.join(" > ");
      }
      function anchorFromFrame(el) {
        var text = norm(el.innerText || el.textContent).slice(0, 200);
        var screen = CFG.screen ? CFG.screen.slice(7, -5).replace(/^\d+[-_]/, "").replace(/[-_]/g, " ") : "";
        var label = [CFG.label, screen, text ? '"' + short(text, 40) + '"' : "<" + el.tagName.toLowerCase() + ">"].filter(Boolean).join(" › ");
        return { tab: CFG.tab, label: label, screen: CFG.screen, selector: cssPath(el), text: text };
      }
      function anchorOf(el) { return CFG.kind === "md" ? anchorFromMd(el) : anchorFromFrame(el); }

      function onThisPage(a) {
        return !!a && a.tab === CFG.tab && (!a.screen || a.screen === CFG.screen);
      }
      function findExact(a) {
        if (!onThisPage(a)) return null;
        if (a.selector) {
          try {
            var hit = document.querySelector(a.selector);
            if (hit && (!a.text || norm(hit.innerText || hit.textContent).indexOf(a.text.slice(0, 60)) === 0)) return hit;
          } catch (e) {}
        }
        if (!a.text) return null;
        var md = CFG.kind === "md";
        var pool = md ? root().querySelectorAll(MD) : (document.body ? document.body.querySelectorAll("*") : []);
        for (var i = 0; i < pool.length; i++) {
          var el = pool[i];
          if (seenText(el).slice(0, 200) === a.text || (md && mdText(el).slice(0, 200) === a.text)) return el;
        }
        return null;
      }
      // What a comment points at; when that text was rewritten since, the heading it sat under.
      function find(a) {
        var el = findExact(a);
        if (!el && onThisPage(a) && CFG.kind === "md" && a.heading) el = document.getElementById(a.heading);
        return el;
      }

      // ---- page styles (outlines sit on the page's own elements) ----
      var style = document.createElement("style");
      style.textContent =
        ".fm-hover{outline:2px solid " + PRIMARY + "!important;outline-offset:2px;cursor:copy!important}" +
        ".fm-c{outline:1px dashed " + PRIMARY + "!important;outline-offset:3px}" +
        ".fm-flash{animation:fmflash 2.6s ease-out 1}" +
        "@keyframes fmflash{0%,55%{background-color:var(--color-primary-subtle,rgba(62,99,221,.22));outline:2px solid " + PRIMARY + ";outline-offset:3px}" +
        "100%{background-color:transparent;outline:2px solid transparent;outline-offset:3px}}" +
        "html.fm-mode,html.fm-mode *{cursor:copy!important}";
      (document.head || document.documentElement).appendChild(style);

      // ---- our own layer: markers and the composer, in a shadow root the page can't style ----
      var host = document.createElement("orc-comments");
      host.style.cssText = "position:absolute;top:0;left:0;width:0;height:0;z-index:2147483647;";
      var shadow = host.attachShadow({ mode: "open" });
      shadow.innerHTML =
        "<style>" +
        ":host{all:initial}" +
        ".m{position:absolute;min-width:18px;height:18px;padding:0 5px;border-radius:9px;border:1.5px solid #fff;background:#3e63dd;color:#fff;" +
        "font:600 10px/15px -apple-system,system-ui,sans-serif;text-align:center;cursor:pointer;box-shadow:0 1px 3px rgba(0,0,0,.35);box-sizing:border-box}" +
        ".m:hover{background:#2f4fc4}" +
        ".box{position:absolute;width:320px;max-width:calc(100vw - 16px);box-sizing:border-box;padding:10px;border-radius:10px;" +
        "background:#fff;color:#1c1c1e;border:1px solid rgba(0,0,0,.14);box-shadow:0 8px 28px rgba(0,0,0,.28);" +
        "font:12px/1.4 -apple-system,system-ui,sans-serif}" +
        ".box.dark{background:#2a2a2d;color:#f2f2f4;border-color:rgba(255,255,255,.16)}" +
        ".where{font-size:11px;color:#6b6b72;margin-bottom:6px;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}" +
        ".dark .where{color:#a8a8b0}.where.err{color:#d43d3d}" +
        "textarea{display:block;width:100%;height:84px;box-sizing:border-box;resize:vertical;padding:6px 8px;border-radius:6px;" +
        "border:1px solid rgba(0,0,0,.2);background:#fff;color:inherit;font:13px/1.4 -apple-system,system-ui,sans-serif;outline:none}" +
        "textarea:focus{border-color:#3e63dd;box-shadow:0 0 0 2px rgba(62,99,221,.3)}" +
        ".dark textarea{background:#1c1c1e;border-color:rgba(255,255,255,.2)}" +
        ".row{display:flex;align-items:center;gap:6px;margin-top:8px}.hint{flex:1;font-size:10.5px;color:#8a8a92}" +
        "button.b{font:12px -apple-system,system-ui,sans-serif;padding:3px 10px;border-radius:6px;border:1px solid rgba(0,0,0,.18);background:transparent;color:inherit;cursor:pointer}" +
        ".dark button.b{border-color:rgba(255,255,255,.22)}" +
        "button.b.primary{background:#3e63dd;border-color:#3e63dd;color:#fff}button.b:disabled{opacity:.5;cursor:default}" +
        "</style><div id='marks'></div>";
      document.documentElement.appendChild(host);
      var marksBox = shadow.getElementById("marks");

      function inUI(target) { return target === host; }

      // ---- comment mode ----
      function targetOf(e) {
        var t = e.target;
        if (t && t.nodeType !== 1) t = t.parentElement;
        if (!t || inUI(t)) return null;
        if (CFG.kind === "md") return t.closest(".md :is(" + MD + ")");
        if (/^(HTML|BODY)$/.test(t.tagName)) return null;
        if (CFG.kind === "page") return t.closest(MD) || t;
        return t;
      }
      function hover(el) {
        if (hovered === el) return;
        if (hovered && hovered !== picked) hovered.classList.remove("fm-hover");
        hovered = el;
        if (el) el.classList.add("fm-hover");
      }
      document.addEventListener("mousemove", function (e) { hover(mode ? targetOf(e) : null); }, true);
      document.addEventListener("click", function (e) {
        if (!mode) return;
        var el = targetOf(e);
        if (!el) return;
        e.preventDefault(); e.stopPropagation();
        openBox(anchorOf(el), el, e.clientX, e.clientY);
      }, true);
      document.addEventListener("keydown", function (e) {
        if (e.key !== "Escape") return;
        if (box) closeBox(); else if (mode) post({ type: "comment.escape" });
      });

      // ---- the composer ----
      function closeBox() {
        if (!box) return;
        box.remove(); box = null;
        if (picked) { picked.classList.remove("fm-hover"); picked = null; }
        post({ type: "comment.box", open: false });
      }
      function openBox(anchor, el, x, y) {
        closeBox();
        picked = el; el.classList.add("fm-hover");
        box = document.createElement("div");
        box.className = "box" + (document.documentElement.getAttribute("data-theme") === "dark" ? " dark" : "");
        box.setAttribute("role", "dialog"); box.setAttribute("aria-label", "New comment");
        var where = document.createElement("div"); where.className = "where"; where.textContent = anchor.label;
        var ta = document.createElement("textarea"); ta.setAttribute("aria-label", "Comment"); ta.placeholder = "Your comment";
        var row = document.createElement("div"); row.className = "row";
        var hint = document.createElement("span"); hint.className = "hint"; hint.textContent = "⌘↵ to save";
        var cancel = document.createElement("button"); cancel.type = "button"; cancel.className = "b"; cancel.textContent = "Cancel";
        var save = document.createElement("button"); save.type = "button"; save.className = "b primary"; save.textContent = "Save";
        row.appendChild(hint); row.appendChild(cancel); row.appendChild(save);
        box.appendChild(where); box.appendChild(ta); box.appendChild(row);
        shadow.appendChild(box);
        var w = box.offsetWidth, h = box.offsetHeight;
        box.style.left = (window.scrollX + Math.max(8, Math.min(window.innerWidth - w - 8, x + 12))) + "px";
        box.style.top = (window.scrollY + Math.max(8, Math.min(window.innerHeight - h - 8, y + 12))) + "px";
        box.__anchor = anchor; box.__where = where; box.__save = save; box.__label = anchor.label;
        function send() {
          if (!ta.value.trim() || save.disabled) return;
          save.disabled = true;
          post({ type: "comment.save", anchor: anchor, body: ta.value });
        }
        cancel.onclick = closeBox;
        save.onclick = send;
        ta.addEventListener("keydown", function (e) {
          if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); send(); }
          if (e.key === "Escape") { e.stopPropagation(); closeBox(); }
        });
        ta.focus();
        post({ type: "comment.box", open: true });
      }
      // The composer follows the page's theme while it is open.
      if (window.MutationObserver) new MutationObserver(function () {
        if (box) box.classList.toggle("dark", document.documentElement.getAttribute("data-theme") === "dark");
      }).observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
      function saved(ok, message) {
        if (!box) return;
        if (ok) return closeBox();
        box.__save.disabled = false;
        box.__where.className = "where err";
        box.__where.textContent = message || "The comment could not be saved.";
      }

      // ---- markers ----
      function place() {
        queued = false;
        var width = document.documentElement.scrollWidth;
        marks.forEach(function (mark) {
          var r = mark.el.getBoundingClientRect();
          mark.node.style.display = r.width || r.height ? "" : "none";
          mark.node.style.left = Math.max(2, Math.min(width - 24, window.scrollX + r.right - 8)) + "px";
          mark.node.style.top = Math.max(2, window.scrollY + r.top - 9) + "px";
        });
      }
      function queue() { if (!queued) { queued = true; requestAnimationFrame(place); } }
      function mark() {
        marks.forEach(function (m) { m.el.classList.remove("fm-c"); });
        marks = []; marksBox.textContent = "";
        comments.forEach(function (c) {
          if (!c.open) return;
          var el = find(c.anchor);
          if (!el) return;
          var existing = marks.filter(function (m) { return m.el === el; })[0];
          if (existing) { existing.ids.push(c.id); existing.node.textContent = existing.ids.length; existing.node.title = existing.ids.join(", "); return; }
          el.classList.add("fm-c");
          var node = document.createElement("button");
          node.type = "button"; node.className = "m"; node.textContent = c.id.replace(/^c/, ""); node.title = c.id;
          node.setAttribute("aria-label", "Comment " + c.id);
          node.onclick = function (e) { e.stopPropagation(); post({ type: "comment.open", id: c.id }); };
          marksBox.appendChild(node);
          marks.push({ el: el, ids: [c.id], node: node });
        });
        place();
      }
      window.addEventListener("resize", queue);
      document.addEventListener("scroll", queue, true);
      window.addEventListener("load", queue);
      if (window.ResizeObserver && document.body) new ResizeObserver(queue).observe(document.body);
      // A page that draws itself after loading (a design screen's script): look for the anchors again.
      var remark = null;
      function later() { clearTimeout(remark); remark = setTimeout(mark, 250); }
      window.addEventListener("load", later);
      if (window.MutationObserver && document.body) new MutationObserver(later).observe(document.body, { childList: true, subtree: true });

      function flash(id) {
        var c = comments.filter(function (x) { return x.id === id; })[0];
        if (!c || !onThisPage(c.anchor)) return { here: false, flashed: false };
        var el = find(c.anchor);
        if (!el) return { here: true, flashed: false };
        el.scrollIntoView({ block: "center" });
        el.classList.remove("fm-flash"); void el.offsetWidth; el.classList.add("fm-flash");
        setTimeout(function () { el.classList.remove("fm-flash"); }, 2700);
        return { here: true, flashed: true };
      }

      function sync(state) {
        mode = !!state.mode;
        document.documentElement.classList.toggle("fm-mode", mode);
        if (!mode) hover(null);
        comments = state.comments || [];
        mark();
        var result = state.flash ? flash(state.flash) : { here: false, flashed: false };
        result.marked = marks.length;
        return result;
      }

      window.__orcComments = {
        sync: sync, saved: saved, anchor: anchorOf, find: find, findExact: findExact, closeBox: closeBox,
        boxOpen: function () { return !!box; }, marks: function () { return marks.map(function (m) { return m.ids.join(","); }); },
        shadow: shadow
      };
      post({ type: "comment.ready" });
    })();
    """#
}
