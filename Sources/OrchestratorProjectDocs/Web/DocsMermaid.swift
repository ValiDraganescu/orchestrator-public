import Foundation

/// Mermaid diagrams in rendered Markdown: a ```` ```mermaid ```` fence becomes the diagram.
///
/// The library (`Resources/web/mermaid.min.js`, mermaid 12.4.1, MIT, about 5.7 MB) is loaded
/// only by a page that has a diagram: a docs page links it from `/app/` (`DocsPageResolver`),
/// the file viewer's preview evaluates `librarySource` once in its web view. `renderScript`
/// does the rest on both: every `pre > code.lang-mermaid` is replaced by its SVG (the block's
/// `data-line` kept, so the preview's scroll sync still finds it), a diagram that doesn't
/// parse stays as code with the error under it, and the diagrams are drawn again in the
/// other theme when the appearance or the page's `data-theme` changes. Rendered SVGs are
/// cached by source and theme, so a live preview re-rendering on every pause doesn't flicker.
public enum DocsMermaid {
    /// The library's name under `/app/`.
    public static let asset = "mermaid.min.js"

    /// Whether rendered body HTML has a diagram (the renderer's class on a fence's `<code>`).
    public static func hasDiagram(_ html: String) -> Bool {
        html.contains("class=\"lang-mermaid\"")
    }

    /// The library's source, read from the bundle on first use; nil when it isn't there.
    public static let librarySource: String? = {
        guard let url = DocsPageResolver.bundledURL(asset) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    /// Defines `window.__orcMermaid()`, which draws the page's diagrams once `mermaid` is loaded
    /// (a no-op before), and redraws them on a theme change.
    public static let renderScript = """
        (function () {
          if (window.__orcMermaid) return;
          var cache = {}, seq = 0, theme = null, running = null, again = false;
          function dark() {
            var t = document.documentElement.getAttribute('data-theme');
            if (t === 'dark') return true;
            if (t === 'light') return false;
            return window.matchMedia('(prefers-color-scheme: dark)').matches;
          }
          function setup() {
            var t = dark() ? 'dark' : 'default';
            if (t === theme) return false;
            theme = t;
            window.mermaid.initialize({ startOnLoad: false, theme: t, securityLevel: 'strict',
              fontFamily: '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif' });
            return true;
          }
          function holder(source, line) {
            var d = document.createElement('div');
            d.className = 'orc-mermaid';
            d.dataset.source = source;
            if (line) d.setAttribute('data-line', line);
            return d;
          }
          // Natural size at most, shrunk to the column but never under 60% of it: a wide chart
          // in a narrow panel scrolls sideways instead of turning into a strip of dots.
          function fit(d) {
            var svg = d.querySelector('svg');
            if (!svg || !svg.viewBox || !svg.viewBox.baseVal) return;
            var w = svg.viewBox.baseVal.width;
            if (!w) return;
            svg.removeAttribute('width');
            svg.style.maxWidth = w + 'px';
            svg.style.width = 'max(100%, ' + Math.round(w * 0.6) + 'px)';
            svg.style.height = 'auto';
          }
          async function draw(d) {
            var source = d.dataset.source, key = theme + '\\n' + source;
            if (cache[key] === undefined) {
              try {
                await window.mermaid.parse(source);
                var out = await window.mermaid.render('orc-mermaid-' + (++seq), source);
                cache[key] = { svg: out.svg };
              } catch (e) {
                cache[key] = { error: String((e && e.message) || e) };
                var stray = document.getElementById('dorc-mermaid-' + seq);
                if (stray) stray.remove();
              }
            }
            var c = cache[key];
            d.classList.toggle('error', !!c.error);
            if (c.svg) { d.innerHTML = c.svg; fit(d); return; }
            d.innerHTML = '';
            var pre = document.createElement('pre'), code = document.createElement('code');
            code.textContent = source;
            pre.appendChild(code);
            var note = document.createElement('div');
            note.className = 'orc-mermaid-error';
            note.textContent = 'Diagram not drawn: ' + c.error;
            d.appendChild(pre);
            d.appendChild(note);
          }
          async function run() {
            var redraw = setup();
            document.querySelectorAll('pre > code.lang-mermaid').forEach(function (code) {
              var pre = code.parentElement, d = holder(code.textContent, pre.getAttribute('data-line'));
              var hit = cache[theme + '\\n' + d.dataset.source];
              if (hit && hit.svg) { d.innerHTML = hit.svg; fit(d); }
              d.dataset.pending = hit ? '' : '1';
              pre.replaceWith(d);
              if (hit) draw(d);
            });
            var all = document.querySelectorAll('div.orc-mermaid');
            for (var i = 0; i < all.length; i++) {
              if (redraw || all[i].dataset.pending === '1') {
                delete all[i].dataset.pending;
                await draw(all[i]);
              }
            }
          }
          window.__orcMermaid = function () {
            if (!window.mermaid) return Promise.resolve();
            if (running) { again = true; return running; }
            running = run().finally(function () {
              running = null;
              if (again) { again = false; window.__orcMermaid(); }
            });
            return running;
          };
          window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', function () { window.__orcMermaid(); });
          new MutationObserver(function () { window.__orcMermaid(); })
            .observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
        })();
        """

    /// The diagrams' CSS; colors come from the page's own `pre` rules.
    public static let style = """
        div.orc-mermaid { margin: 0.9em 0; overflow-x: auto; text-align: center; }
        div.orc-mermaid.error { text-align: left; }
        div.orc-mermaid .orc-mermaid-error { margin-top: 4px; font-size: 0.85em; color: #e06c75; white-space: pre-wrap; }
        """
}
