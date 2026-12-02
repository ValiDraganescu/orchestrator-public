// === Orchestrator X drafts: the article composer ===
// On x.com/compose/articles (new and /edit/<id>): the amber "Orchestrator
// drafts" button (fixed, bottom right, so it doesn't depend on x.com's
// toolbar markup) lists article drafts. Picking one loads the title, the
// body through the editor's own state, the header image and each inline
// image at its marker, then runs the check and shows the result in the
// amber panel. The draft becomes `loaded` with the x.com edit URL; a
// publish x.com reports in this tab marks it `published`.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const core = ns.xArticlesCore;
  const LOG = "[Orchestrator x-articles]";
  const FLAG = "data-orc-xa";
  const ARMED_KEY = "orc-xarticle-armed";
  const PUBLISH_TAG = "orc-x-article-publish";

  const ui = () => ns.xDraftsUI;
  const client = () => ns.xDraftsClient;
  const editor = () => ns.xArticlesEditor;

  // -- Button + picker -------------------------------------------------------

  let button = null;
  let picker = null;
  let panel = null;
  let busy = false;

  function buildButton() {
    const { h, icons } = ui();
    const badge = h("span", { class: "orc-xd-badge", hidden: true }, "0");
    const btn = h("button", {
      type: "button",
      class: "orc-xd-btn orc-xa-float",
      [FLAG]: "button",
      "aria-haspopup": "listbox",
      "aria-expanded": "false",
      title: "Orchestrator drafts: articles (⌥D)",
      onClick: (e) => { e.preventDefault(); e.stopPropagation(); togglePicker(); },
    }, icons.thread({ size: 16 }), "Orchestrator drafts", badge);
    refreshCount(btn, badge);
    return btn;
  }

  function refreshCount(btn, badge) {
    client().listDrafts().then((drafts) => {
      const n = core.openArticles(drafts).length;
      badge.textContent = String(n);
      badge.hidden = n === 0;
    }).catch((e) => {
      btn.classList.add("orc-xd-btn-offline");
      btn.title = `Orchestrator drafts unavailable: ${e.message}`;
    });
  }

  function closePicker() {
    if (!picker) return;
    picker.el.remove();
    button.setAttribute("aria-expanded", "false");
    document.removeEventListener("mousedown", picker.outside, true);
    picker = null;
  }

  function togglePicker() {
    if (picker) closePicker();
    else openPicker();
  }

  function openPicker() {
    const { h, icons } = ui();
    let drafts = [];
    const list = h("div", { class: "orc-xd-list", role: "listbox", "aria-label": "Orchestrator article drafts" },
      h("div", { class: "orc-xd-empty" }, "Loading…"));
    const input = h("input", { class: "orc-xd-search-input", placeholder: "Search articles", "aria-label": "Search articles" });

    function render() {
      list.textContent = "";
      const shown = ns.xDraftsCore.searchDrafts(core.openArticles(drafts), input.value);
      if (!shown.length) {
        list.appendChild(h("div", { class: "orc-xd-empty" },
          drafts.length ? "No article draft matches." : "No article drafts yet. Ask an agent to write one (x_create_article_draft)."));
        return;
      }
      for (const d of shown) {
        const a = d.article || {};
        const warn = a.warning_count ? ` · ${a.warning_count} warning${a.warning_count === 1 ? "" : "s"}` : "";
        list.appendChild(h("button", {
          type: "button", role: "option", class: "orc-xd-item",
          onClick: () => { closePicker(); pick(d); },
        },
          h("div", { class: "orc-xd-thumb" }, "article"),
          h("div", { class: "orc-xd-item-body" },
            h("div", { class: "orc-xd-item-meta" },
              h("span", { class: "orc-xd-kind orc-xd-kind-thread" }, "Article"),
              h("span", null, `${core.articleLabel(d).replace(/^Article · ?/, "") || "text only"}${warn}`),
              d.status === "loaded" ? h("span", null, "· loaded before") : null),
            h("div", { class: "orc-xd-item-title" }, d.title),
            h("div", { class: "orc-xd-preview" }, d.preview || ""),
            h("div", { class: "orc-xd-source" }, ns.xDraftsCore.sourceLine(d)))));
      }
    }

    input.addEventListener("input", render);
    input.addEventListener("keydown", (e) => {
      if (e.key === "Escape") { e.stopPropagation(); closePicker(); button.focus(); }
      if (e.key === "Enter") {
        const first = list.querySelector(".orc-xd-item");
        if (first) first.click();
      }
    });

    const el = h("div", { class: "orc-xd-picker orc-xa-picker", [FLAG]: "picker" },
      h("div", { class: "orc-xd-picker-head" },
        h("div", { class: "orc-xd-picker-title" }, h("span", null, "Article drafts"), h("span", { class: "orc-xd-mono" }, "synced from the app")),
        h("label", { class: "orc-xd-search" }, icons.search({ size: 16 }), input)),
      list,
      h("div", { class: "orc-xd-picker-foot" }, h("span", null, "Loads title, body, header and images into this editor"), h("span", { class: "orc-xd-mono" }, "⌥D")));
    document.body.appendChild(el);
    button.setAttribute("aria-expanded", "true");
    const outside = (e) => { if (!el.contains(e.target) && !button.contains(e.target)) closePicker(); };
    document.addEventListener("mousedown", outside, true);
    picker = { el, outside };
    input.focus();

    client().listDrafts(true).then((all) => { drafts = all; render(); }).catch((e) => {
      list.textContent = "";
      list.appendChild(h("div", { class: "orc-xd-empty orc-xd-error" }, `Can't reach Orchestrator: ${e.message}`));
    });
  }

  // -- Panel -------------------------------------------------------------

  function openPanel(title) {
    const { h, icons } = ui();
    if (panel) panel.el.remove();
    const steps = h("div", { class: "orc-xa-steps" });
    const text = h("span", { class: "orc-xd-banner-text" }, "Loading ", h("b", null, title));
    const close = h("button", { type: "button", class: "orc-xd-link", onClick: () => { panel.el.remove(); panel = null; } }, "Close");
    const el = h("div", { class: "orc-xd-banner orc-xa-panel", [FLAG]: "panel", role: "status" },
      h("div", { class: "orc-xd-banner-line" }, icons.check({ size: 16, stroke: "#F2A93B" }), text, close),
      steps);
    document.body.appendChild(el);
    const rows = new Map();
    panel = {
      el,
      headline(...parts) { text.textContent = ""; text.append(...parts); },
      step(key, label, status) {
        let row = rows.get(key);
        if (!row) {
          const st = h("span", { class: "orc-xd-file-status" });
          row = { el: h("div", { class: "orc-xd-file" }, h("span", { class: "orc-xd-file-name" }, label), " · ", st), st };
          rows.set(key, row);
          steps.appendChild(row.el);
        }
        row.st.textContent = status;
        row.el.classList.toggle("orc-xd-file-failed", /^failed|^check:|left|without/.test(status));
      },
      append(node) { el.appendChild(node); },
    };
    return panel;
  }

  // -- Load ------------------------------------------------------------------

  async function pick(summary) {
    if (busy) return;
    busy = true;
    try {
      await loadArticle(summary);
    } catch (e) {
      console.warn(LOG, "load failed:", e);
      if (panel) panel.headline("Couldn't load the article: ", e.message);
      else ui().toast(`Couldn't load the article: ${e.message}`, { isError: true });
    } finally {
      busy = false;
    }
  }

  async function confirmReplace(p, blocks) {
    if (blocks <= 1) return true;
    const { h } = ui();
    return new Promise((resolve) => {
      const row = h("div", { class: "orc-xd-banner-line orc-xa-confirm" },
        h("span", null, `This editor already has ${blocks} blocks; loading replaces the body.`),
        h("button", { type: "button", class: "orc-xd-primary", onClick: () => { row.remove(); resolve(true); } }, "Replace"),
        h("button", { type: "button", class: "orc-xd-link", onClick: () => { row.remove(); resolve(false); } }, "Cancel"));
      p.append(row);
    });
  }

  async function loadArticle(summary) {
    const { h } = ui();
    const E = editor();
    const p = openPanel(summary.title);
    p.step("fetch", "draft", "fetching");
    const draft = await client().getDraft(summary.id, true);
    const plan = core.buildArticleLoadPlan(draft);
    if (plan.problems.length) throw new Error(plan.problems.join("; "));
    p.step("fetch", "draft", plan.summary);

    p.step("editor", "editor", "waiting for x.com's editor");
    const found = await E.findEditor();
    if (!(await confirmReplace(p, found.blocks))) {
      p.headline("Load cancelled");
      return;
    }
    p.step("editor", "editor", "ready");

    // Files first, so the editor work runs in one go.
    const files = new Map();
    for (const f of core.planFiles(plan)) {
      p.step(f.key, f.label, "fetching 0%");
      try {
        files.set(f.key, await client().fetchMediaFile(plan.draftId, f.media, (x) => p.step(f.key, f.label, `fetching ${Math.round(x * 100)}%`)));
        p.step(f.key, f.label, "ready");
      } catch (e) {
        p.step(f.key, f.label, `failed: ${e.message}`);
      }
    }

    p.step("title", "title", "setting");
    const t = await E.bridge("title", { text: plan.title }).catch((e) => ({ set: false, error: e.message }));
    p.step("title", "title", t.set ? "set" : "failed: type the title by hand");

    p.step("body", "body", "loading");
    const loaded = await E.loadBody(plan.raw);
    p.step("body", "body", `${loaded.blocks} blocks loaded`);

    if (plan.header) {
      const file = files.get(plan.header.id);
      if (file) {
        p.step(plan.header.id, `header · ${plan.header.name}`, "uploading");
        try {
          p.step(plan.header.id, `header · ${plan.header.name}`, await E.uploadHeader(file));
        } catch (e) {
          p.step(plan.header.id, `header · ${plan.header.name}`, `failed: ${e.message}`);
        }
      }
    }

    for (const img of plan.images) {
      const key = img.media.id;
      const lbl = `${img.name} · ${img.media.name}`;
      const file = files.get(key);
      if (!file) continue;
      p.step(key, lbl, "inserting");
      try {
        const r = await E.insertImage(img, file);
        p.step(key, lbl, `${r.placed ? "inserted at its marker" : "inserted, but not right after its marker: check its position"}${img.alt ? (r.captioned ? " · caption set" : " · add the caption by hand") : ""}`);
      } catch (e) {
        p.step(key, lbl, `failed: ${e.message} (insert it at ${img.marker} by hand)`);
      }
    }

    const result = await runCheck(p, plan);
    arm(plan.draftId);
    recordLoaded(plan.draftId);
    p.headline(result.ok ? "Loaded " : "Loaded with problems: ", h("b", null, plan.title),
      result.ok ? " · review it in Preview, then Publish" : "");
    p.append(h("div", { class: "orc-xd-banner-line" },
      h("button", { type: "button", class: "orc-xd-link", onClick: () => runCheck(p, plan) }, "Run the check again")));
  }

  async function runCheck(p, plan) {
    const snapshot = await editor().bridge("snapshot");
    const result = core.checkArticle(snapshot, plan);
    p.step("check", "check", core.checkLine(result));
    console.log(LOG, "check", result.report);
    return result;
  }

  /** Record `loaded` once x.com shows the draft's edit URL. */
  async function recordLoaded(draftId) {
    const E = ns.xDraftsEditor;
    const id = await E.waitFor(() => core.editIdFromPath(window.location.pathname), 20000, 500);
    try {
      await client().markArticle(draftId, "loaded", id ? core.editUrl(id) : window.location.href);
    } catch (e) {
      console.warn(LOG, "recording loaded failed:", e && e.message);
    }
  }

  // -- Publish ---------------------------------------------------------------

  function arm(draftId) {
    try { sessionStorage.setItem(ARMED_KEY, JSON.stringify({ draftId, armedAt: Date.now() })); } catch (_e) { /* ignore */ }
  }

  function armed() {
    try { return JSON.parse(sessionStorage.getItem(ARMED_KEY) || "null"); } catch (_e) { return null; }
  }

  async function onMessage(event) {
    if (event.source !== window || !event.data || event.data.source !== PUBLISH_TAG) return;
    const a = armed();
    if (!a) return;
    const url = core.publishedUrl(event.data.response, window.location.pathname);
    try {
      const draft = await client().markArticle(a.draftId, "published", url);
      sessionStorage.removeItem(ARMED_KEY);
      ui().toast(`Published “${draft.title}”.`, url ? { actionLabel: "View", actionHref: url } : undefined);
    } catch (e) {
      ui().toast(`Published, but Orchestrator could not record it: ${e.message}`, { isError: true });
    }
  }

  // -- Scan + hotkey -----------------------------------------------------------

  function scan() {
    const here = core.isArticleComposerPath(window.location.pathname);
    if (here && !(button && document.body.contains(button))) {
      button = buildButton();
      document.body.appendChild(button);
    } else if (!here && button) {
      closePicker();
      button.remove();
      button = null;
    }
  }

  function onKey(e) {
    if (!e.altKey || e.code !== "KeyD" || e.metaKey || e.ctrlKey) return;
    if (!button || !document.body.contains(button)) return;
    e.preventDefault();
    e.stopPropagation();
    togglePicker();
  }

  function start() {
    document.addEventListener("keydown", onKey, true);
    window.addEventListener("message", onMessage);
  }

  ns.xArticlesCompose = { scan, start, loadArticle };
})();
