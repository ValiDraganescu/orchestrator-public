// === Orchestrator popup ===
// X drafts (In progress / Drafts / Posted). Data comes through the background
// relay → native host → app, same as the x.com content scripts.

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const core = window.Orchestrator.xDraftsCore;
  const articles = window.Orchestrator.xArticlesCore;

  function call(event, args) {
    return new Promise((resolve, reject) => {
      browser.runtime.sendMessage({ kind: "xdrafts", event, args: args || {} }, (response) => {
        const lastErr = browser.runtime.lastError;
        if (lastErr) return reject(new Error(lastErr.message));
        if (!response || !response.ok) return reject(new Error((response && response.error) || "no response"));
        resolve(response.result);
      });
    });
  }

  function h(tag, attrs, ...children) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === null || v === undefined || v === false) continue;
      if (k === "class") el.className = v;
      else if (k.startsWith("on") && typeof v === "function") el.addEventListener(k.slice(2).toLowerCase(), v);
      else el.setAttribute(k, String(v));
    }
    for (const c of children.flat()) {
      if (c === null || c === undefined || c === false) continue;
      el.appendChild(typeof c === "string" ? document.createTextNode(c) : c);
    }
    return el;
  }

  function openTab(url) {
    browser.tabs.create({ url });
    window.close();
  }

  function setConn(state, label) {
    const conn = document.getElementById("conn");
    conn.dataset.state = state;
    document.getElementById("conn-label").textContent = label;
  }

  /** "v0.4.0 · 15 Oct 09:41": manifest version + build.json (build.sh). */
  function showVersion() {
    const el = document.getElementById("version");
    const v = `v${browser.runtime.getManifest().version}`;
    el.textContent = v;
    fetch(browser.runtime.getURL("build.json")).then((r) => r.json()).then((b) => {
      const t = new Date(b.builtAt);
      if (Number.isNaN(t.getTime())) return;
      const when = t.toLocaleString(undefined, { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
      el.textContent = `${v} · ${when}`;
      el.title = `Extension ${v}, built ${t.toLocaleString()}`;
      // Chrome reads popup files from disk on every open, but the manifest
      // and the x.com scripts only on reload: a newer build on disk means
      // the browser still runs the old one.
      if (b.version && `v${b.version}` !== v) {
        el.textContent = `${v} running · v${b.version} built: reload the extension`;
        el.classList.add("version-stale");
      }
    }).catch(() => { /* unbuilt checkout: version only */ });
  }

  // -- X drafts ------------------------------------------------------------

  function section(title, accent) {
    return h("div", { class: `section${accent ? " section-accent" : ""}` }, title);
  }

  // An article loaded in x.com's editor: open it, or mark it published
  // when x.com's publish wasn't seen (another tab, a changed API).
  function articleCard(d, rerender) {
    const a = d.article || {};
    const url = a.edit_url || "https://x.com/compose/articles";
    const editPath = a.edit_url ? new URL(a.edit_url).pathname : "";
    const mark = h("button", { class: "secondary", onClick: async () => {
      mark.disabled = true;
      try {
        await call("x_article_mark", { id: d.id, state: "published", url: articles.publishedUrl(null, editPath) || undefined });
        rerender();
      } catch (e) {
        mark.textContent = `Failed: ${e.message}`;
      }
    } }, "Mark published");
    return h("div", { class: "card" },
      h("div", { class: "card-head" }, h("span", { class: "card-title" }, d.title), h("span", { class: "mono amber-soft" }, "Article · loaded")),
      h("a", { class: "primary", href: url, onClick: (e) => { e.preventDefault(); openTab(url); } }, "Open in x.com's editor"),
      mark,
      h("span", { class: "hint" }, "Review it in Preview and press Publish on x.com"));
  }

  function progressCard(d, rerender) {
    if (d.kind === "article") return articleCard(d, rerender);
    const p = core.threadProgress(d);
    const bars = h("div", { class: "bars", "aria-hidden": "true" },
      p.dots.map((s) => h("span", { class: `bar bar-${s}` })));
    const url = p.lastPosted ? p.lastPosted.url : "https://x.com";
    return h("div", { class: "card" },
      h("div", { class: "card-head" }, h("span", { class: "card-title" }, d.title), h("span", { class: "mono amber-soft" }, p.label)),
      bars,
      h("a", { class: "primary", href: url, onClick: (e) => { e.preventDefault(); openTab(url); } }, `Reply with post ${p.nextNumber}`),
      h("span", { class: "hint" }, `Opens your last post in this thread with post ${p.nextNumber} ready to fill`));
  }

  function draftRow(d) {
    if (d.kind === "article") {
      const url = (d.article && d.article.edit_url) || "https://x.com/compose/articles";
      return h("button", { class: "row", title: "Open x.com's article editor", onClick: () => openTab(url) },
        h("div", { class: "thumb" }, core.thumbLabel(d)),
        h("div", { class: "row-body" }, h("span", { class: "row-title" }, d.title),
          h("span", { class: "row-meta" }, `${articles.articleLabel(d)} · ${core.sourceLine(d)}`)));
    }
    const meta = `${d.kind === "thread" ? `Thread · ${d.post_count}` : "Post"} · ${core.mediaLabel(d)} · ${core.sourceLine(d)}`;
    return h("button", { class: "row", title: "Open the x.com composer", onClick: () => openTab("https://x.com/compose/post") },
      h("div", { class: "thumb" }, core.thumbLabel(d)),
      h("div", { class: "row-body" }, h("span", { class: "row-title" }, d.title), h("span", { class: "row-meta" }, meta)));
  }

  function postedRow(d) {
    if (d.kind === "article") {
      const url = d.article && (d.article.published_url || d.article.edit_url);
      return h("div", { class: "row" },
        h("div", { class: "thumb" }, core.thumbLabel(d)),
        h("div", { class: "row-body" },
          h("span", { class: "row-title" }, d.title),
          h("span", { class: "row-meta" }, "Article · ",
            url ? h("a", { href: url, onClick: (e) => { e.preventDefault(); openTab(url); } }, "view on x.com") : "published")));
    }
    const p = core.threadProgress(d);
    const first = (d.posted || []).find((x) => x.index === 0) || p.lastPosted;
    const kind = d.kind === "thread" ? `Thread · ${p.postedCount} of ${p.total}` : "Post";
    return h("div", { class: "row" },
      h("div", { class: "thumb" }, core.thumbLabel(d)),
      h("div", { class: "row-body" },
        h("span", { class: "row-title" }, d.title),
        h("span", { class: "row-meta" }, `${kind} · `,
          first ? h("a", { href: first.url, onClick: (e) => { e.preventDefault(); openTab(first.url); } }, "view on x.com") : "posted")));
  }

  async function renderDrafts(panel) {
    panel.replaceChildren(h("div", { class: "empty" }, "Loading…"));
    let drafts;
    try {
      drafts = (await call("x_list_drafts", { include_posts: false })).drafts || [];
      setConn("ok", "App connected");
    } catch (e) {
      setConn("off", "App not reachable");
      panel.replaceChildren(h("div", { class: "empty error" }, `Can't reach Orchestrator: ${e.message}`));
      return;
    }
    const g = core.groupDrafts(drafts);
    const out = [];
    const rerender = () => renderDrafts(panel);
    if (g.inProgress.length) out.push(section("In progress", true), ...g.inProgress.map((d) => progressCard(d, rerender)));
    out.push(section("Drafts"));
    out.push(g.drafts.length ? h("div", null, g.drafts.map(draftRow)) : h("div", { class: "empty" }, "No drafts waiting."));
    if (g.posted.length) out.push(section("Posted"), h("div", null, g.posted.map(postedRow)));
    panel.replaceChildren(...out);
  }

  showVersion();
  renderDrafts(document.getElementById("panel-drafts"));
})();
