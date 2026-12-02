// === Orchestrator X drafts: continue a thread from the reply box ===
// On a post page (/…/status/<id>) whose post was recorded from a draft
// thread, a strip above the reply box shows "k of n posted", a chip per
// remaining post (the next one highlighted) and "Fill post N", which puts
// that post's text and media into the reply box. Once the reply is out
// (recorded by x-drafts-posted.js) the strip advances and links to the new
// post, because the next one must reply to it to keep the chain.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const core = ns.xDraftsCore;
  const LOG = "[Orchestrator x-drafts]";
  const FLAG = "data-orc-xd";
  const CACHE_MS = 15000;

  const ui = () => ns.xDraftsUI;
  const ed = () => ns.xDraftsEditor;
  const client = () => ns.xDraftsClient;

  // tweet id → { at, hit }
  const lookups = new Map();
  let current = null; // { tweetId, hit, selected, filled, justPosted }

  async function lookup(tweetId, force) {
    const cached = lookups.get(tweetId);
    if (!force && cached && Date.now() - cached.at < CACHE_MS) return cached.hit;
    const hit = await client().findByTweet(tweetId);
    lookups.set(tweetId, { at: Date.now(), hit });
    return hit;
  }

  /** The inline reply editor on a post page (not inside a dialog). */
  function replyEditor() {
    const S = ed().XD_SELECTORS;
    for (const el of document.querySelectorAll(S.editorSlot(0))) {
      if (!el.closest(S.dialog)) return ed().editable(el);
    }
    return null;
  }

  function removeStrip() {
    document.querySelectorAll(`[${FLAG}="strip"]`).forEach((s) => s.remove());
  }

  function render() {
    removeStrip();
    if (!current || !current.hit || !current.hit.found) return;
    const editor = replyEditor();
    if (!editor) return;
    const { h, icons } = ui();
    const draft = current.hit.draft;
    const ctx = core.replyContext(draft, current.hit.index);
    const p = ctx.progress;

    const dots = h("div", { class: "orc-xd-dots", role: "img", "aria-label": p.label },
      p.dots.map((d) => h("span", { class: `orc-xd-dot orc-xd-dot-${d}` })));
    const head = h("div", { class: "orc-xd-strip-head" },
      icons.thread({ size: 16, stroke: "#F2A93B" }),
      h("span", { class: "orc-xd-strip-title" }, draft.title),
      dots,
      h("span", { class: "orc-xd-mono orc-xd-muted" }, p.label));

    let body;
    if (current.justPosted && current.justPosted.url && !p.done) {
      body = h("div", { class: "orc-xd-strip-note" },
        `Post ${current.justPosted.index + 1} is out. Post ${p.nextNumber} replies to it: `,
        h("a", { href: current.justPosted.url, class: "orc-xd-link" }, `continue on post ${current.justPosted.index + 1} →`));
    } else if (ctx.mode === "done") {
      body = h("div", { class: "orc-xd-strip-note" }, "Every post of this thread is out.");
    } else if (ctx.mode === "continue") {
      body = h("div", { class: "orc-xd-strip-note" },
        `This thread continues from post ${p.lastPosted.index + 1}: `,
        h("a", { href: ctx.continueUrl, class: "orc-xd-link" }, `open post ${p.lastPosted.index + 1} →`));
    } else {
      const selected = current.selected ?? p.nextIndex;
      const post = (draft.posts || []).find((x) => x.index === selected);
      const chips = h("div", { class: "orc-xd-chips" }, p.chips.map((c) => h("button", {
        type: "button",
        class: `orc-xd-chip${c.index === selected ? " orc-xd-chip-on" : ""}`,
        onClick: () => { current.selected = c.index; current.filled = false; render(); },
      }, `Post ${c.number}${c.next ? " · next" : ""}`)));
      const media = (post && post.media) || [];
      const mediaLine = media.length
        ? `With ${media.length === 1 ? `1 ${media[0].type}` : `${media.length} media`}: ${media.map((m) => m.name).join(", ")}`
        : "Text only";
      body = h("div", null, chips, current.filled
        ? h("div", { class: "orc-xd-strip-note" },
            `Post ${selected + 1} is in the reply box. After you reply, post ${Math.min(selected + 2, p.total)} will be offered here.`)
        : h("div", null,
            h("div", { class: "orc-xd-strip-next" },
              h("div", { class: "orc-xd-strip-text" }, post ? post.text : ""),
              h("button", { type: "button", class: "orc-xd-primary", onClick: () => fill(selected) }, `Fill post ${selected + 1}`)),
            h("div", { class: "orc-xd-muted orc-xd-small" }, mediaLine)));
    }

    const strip = h("div", { class: "orc-xd-strip", [FLAG]: "strip" }, head, body);
    current.statusSlot = h("div", { class: "orc-xd-strip-files" });
    strip.appendChild(current.statusSlot);
    const block = composerBlock(editor);
    block.insertBefore(strip, block.firstChild);
  }

  /**
   * The reply composer's own block: the highest ancestor holding no post
   * (article) and no other editor. The strip goes INSIDE it, at the top —
   * x.com's timeline cells are virtualized, so a new sibling would overlap.
   */
  function composerBlock(editor) {
    let node = editor;
    for (;;) {
      const parent = node.parentElement;
      if (!parent || parent === document.body) break;
      if (parent.querySelector("article") || parent.querySelectorAll(ed().XD_SELECTORS.anyEditor).length > 1) break;
      node = parent;
    }
    return node === editor ? editor.parentElement : node;
  }

  async function fill(index) {
    const E = ed();
    const editor = replyEditor();
    if (!editor || !current) return;
    const draft = current.hit.draft;
    const plan = core.buildFillPlan(draft, { mode: "reply", index });
    const step = plan.steps[0];
    if (!step) return;
    const status = ui().fileStatusList(step.media.map((m) => ({ key: m.id, label: m.name })));
    try {
      const files = [];
      for (const m of step.media) {
        status.set(m.id, "fetching", 0);
        if (current.statusSlot) current.statusSlot.replaceChildren(status.el);
        files.push(await client().fetchMediaFile(draft.id, m, (f) => status.set(m.id, "fetching", f)));
        status.set(m.id, "ready");
      }
      await E.clearText(editor);
      const how = await E.insertText(editor, step.text);
      console.log(LOG, `reply post ${step.number}: text via ${how}`);
      if (files.length) {
        const res = await E.attachFiles(editor, files, null, (st) => step.media.forEach((m) => status.set(m.id, st)));
        step.media.forEach((m) => status.set(m.id, res === "unconfirmed" ? "sent to x.com (check the preview)" : res));
      }
      ns.xDraftsPosted.arm(plan, { inReplyTo: current.tweetId });
      current.filled = true;
      render();
      if (files.length && current.statusSlot) current.statusSlot.replaceChildren(status.el);
    } catch (e) {
      console.warn(LOG, "reply fill failed:", e);
      ui().toast(`Couldn't fill post ${index + 1}: ${e.message}`, { isError: true });
    }
  }

  async function scan() {
    const tweetId = core.statusIdFromPath(window.location.pathname);
    if (!tweetId) {
      if (current) { current = null; removeStrip(); }
      return;
    }
    if (!current || current.tweetId !== tweetId) {
      current = { tweetId, hit: null, selected: null, filled: false, justPosted: null };
      removeStrip();
      try {
        const hit = await lookup(tweetId);
        if (!current || current.tweetId !== tweetId) return;
        current.hit = hit;
      } catch (e) {
        console.log(LOG, "draft lookup failed:", e.message);
        return;
      }
    }
    if (current.hit && current.hit.found && !document.querySelector(`[${FLAG}="strip"]`)) render();
  }

  function onChanged(e) {
    const d = e.detail || {};
    lookups.clear();
    if (!current || !current.hit || !current.hit.found || !d.draft || d.draft.id !== current.hit.draft.id) return;
    current.hit = { found: true, index: current.hit.index, draft: d.draft };
    current.justPosted = { index: d.index, url: d.url };
    current.filled = false;
    current.selected = null;
    render();
  }

  function start() {
    document.addEventListener("orc-xdrafts-changed", onChanged);
  }

  ns.xDraftsReply = { scan, start };
})();
