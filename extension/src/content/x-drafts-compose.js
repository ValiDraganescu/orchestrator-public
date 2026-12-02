// === Orchestrator X drafts: compose modal ===
// Adds an amber "Orchestrator drafts" button (with a count) next to
// x.com's own "Drafts" link in the compose modal. It opens a searchable
// list; picking a draft fills the composer — the whole thread through
// x.com's "+" posts, or only the first post with the rest left for
// replies — downloads and attaches the media with per-file status, and
// shows a "Filled from … · Undo" banner. ⌥D toggles the list.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const core = ns.xDraftsCore;
  const LOG = "[Orchestrator x-drafts]";
  const FLAG = "data-orc-xd";
  const MODE_KEY = "orc-xd-fill-mode";

  const ui = () => ns.xDraftsUI;
  const ed = () => ns.xDraftsEditor;
  const client = () => ns.xDraftsClient;

  function getMode() {
    try { return localStorage.getItem(MODE_KEY) === "first" ? "first" : "thread"; } catch (_e) { return "thread"; }
  }

  function setMode(m) {
    try { localStorage.setItem(MODE_KEY, m); } catch (_e) { /* ignore */ }
  }

  // -- Button ------------------------------------------------------------

  /** Posts and threads still to post; articles have their own composer. */
  function openDrafts(drafts) {
    return drafts.filter((d) => d.kind !== "article" && d.status !== "posted");
  }

  function buildButton(dialog) {
    const { h, icons } = ui();
    const badge = h("span", { class: "orc-xd-badge", hidden: true }, "0");
    const btn = h("button", {
      type: "button",
      class: "orc-xd-btn",
      [FLAG]: "button",
      "aria-haspopup": "listbox",
      "aria-expanded": "false",
      title: "Orchestrator drafts (⌥D)",
      onClick: (e) => { e.preventDefault(); e.stopPropagation(); togglePicker(dialog, btn); },
    }, icons.thread({ size: 16 }), "Orchestrator drafts", badge);
    client().listDrafts().then((drafts) => {
      const n = openDrafts(drafts).length;
      badge.textContent = String(n);
      badge.hidden = n === 0;
    }).catch((e) => {
      btn.classList.add("orc-xd-btn-offline");
      btn.title = `Orchestrator drafts unavailable: ${e.message}`;
    });
    return btn;
  }

  function inject(dialog) {
    if (dialog.querySelector(`[${FLAG}="button"]`)) return;
    const S = ed().XD_SELECTORS;
    const btn = buildButton(dialog);
    const drafts = dialog.querySelector(S.draftsLink);
    if (drafts && drafts.parentNode) {
      drafts.parentNode.insertBefore(btn, drafts);
      return;
    }
    const close = dialog.querySelector(S.closeButton);
    const bar = close && close.parentElement && close.parentElement.parentElement;
    if (bar) bar.appendChild(btn);
    else dialog.insertBefore(btn, dialog.firstChild);
  }

  // -- Picker ------------------------------------------------------------

  let picker = null;

  function closePicker() {
    if (!picker) return;
    picker.el.remove();
    picker.button.setAttribute("aria-expanded", "false");
    document.removeEventListener("mousedown", picker.outside, true);
    picker = null;
  }

  function togglePicker(dialog, button) {
    if (picker) { closePicker(); return; }
    openPicker(dialog, button);
  }

  function openPicker(dialog, button) {
    const { h, icons } = ui();
    let mode = getMode();
    let drafts = [];
    const list = h("div", { class: "orc-xd-list", role: "listbox", "aria-label": "Orchestrator drafts" },
      h("div", { class: "orc-xd-empty" }, "Loading…"));
    const input = h("input", { class: "orc-xd-search-input", placeholder: "Search drafts", "aria-label": "Search drafts" });
    const modeBtn = (value, label) => h("button", {
      type: "button", class: "orc-xd-mode", "data-mode": value,
      onClick: () => { mode = value; setMode(value); paintModes(); },
    }, label);
    const modes = [modeBtn("thread", "Whole thread"), modeBtn("first", "First post, rest as replies")];
    function paintModes() {
      for (const b of modes) b.classList.toggle("orc-xd-mode-on", b.getAttribute("data-mode") === mode);
    }
    paintModes();

    function render() {
      list.textContent = "";
      const shown = core.searchDrafts(openDrafts(drafts), input.value);
      if (!shown.length) {
        list.appendChild(h("div", { class: "orc-xd-empty" },
          drafts.length ? "No draft matches." : "No drafts yet. Ask an agent to write one (x_create_draft)."));
        return;
      }
      for (const d of shown) {
        const posting = d.status === "posting";
        list.appendChild(h("button", {
          type: "button", role: "option", class: "orc-xd-item",
          onClick: () => { closePicker(); pick(dialog, d, mode); },
        },
          h("div", { class: "orc-xd-thumb" }, core.thumbLabel(d)),
          h("div", { class: "orc-xd-item-body" },
            h("div", { class: "orc-xd-item-meta" },
              h("span", { class: `orc-xd-kind orc-xd-kind-${d.kind}` }, core.kindLabel(d)),
              h("span", null, posting ? `${core.threadProgress(d).label} · continue from the reply box` : core.mediaLabel(d))),
            h("div", { class: "orc-xd-item-title" }, d.title),
            h("div", { class: "orc-xd-preview" }, d.preview || ""),
            h("div", { class: "orc-xd-source" }, core.sourceLine(d)))));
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

    const el = h("div", { class: "orc-xd-picker", [FLAG]: "picker" },
      h("div", { class: "orc-xd-picker-head" },
        h("div", { class: "orc-xd-picker-title" }, h("span", null, "Orchestrator drafts"), h("span", { class: "orc-xd-mono" }, "synced from the app")),
        h("label", { class: "orc-xd-search" }, icons.search({ size: 16 }), input),
        h("div", { class: "orc-xd-modes" }, h("span", null, "Fill a thread as"), modes)),
      list,
      h("div", { class: "orc-xd-picker-foot" }, h("span", null, "Click a draft to fill the composer"), h("span", { class: "orc-xd-mono" }, "⌥D")));

    // Inside the dialog, so x.com's modal focus trap lets the search box
    // keep focus. position: fixed; corrected if an ancestor transforms.
    const r = button.getBoundingClientRect();
    const top = Math.round(r.bottom + 8);
    const left = Math.round(Math.max(8, Math.min(r.left, window.innerWidth - 436)));
    el.style.top = `${top}px`;
    el.style.left = `${left}px`;
    dialog.appendChild(el);
    const placed = el.getBoundingClientRect();
    if (Math.abs(placed.top - top) > 1 || Math.abs(placed.left - left) > 1) {
      el.style.top = `${top - (placed.top - top)}px`;
      el.style.left = `${left - (placed.left - left)}px`;
    }
    button.setAttribute("aria-expanded", "true");
    const outside = (e) => { if (!el.contains(e.target) && !button.contains(e.target)) closePicker(); };
    document.addEventListener("mousedown", outside, true);
    picker = { el, button, outside };
    input.focus();

    client().listDrafts(true).then((all) => { drafts = all; render(); }).catch((e) => {
      list.textContent = "";
      list.appendChild(h("div", { class: "orc-xd-empty orc-xd-error" }, `Can't reach Orchestrator: ${e.message}`));
    });
  }

  // -- Fill --------------------------------------------------------------

  // A second fill into a filled composer interleaves with x.com's own
  // state (doubled text, media on the wrong post, an emptied post), so
  // one fill runs at a time and only into an empty composer.
  const filling = new WeakSet();

  async function pick(dialog, draft, mode) {
    if (draft.status === "posting") {
      const p = core.threadProgress(draft);
      if (p.lastPosted) window.location.assign(p.lastPosted.url);
      return;
    }
    if (filling.has(dialog)) {
      ui().toast("Still filling the last draft; its progress is in the amber banner.", { isError: true });
      return;
    }
    if (!ed().composerEmpty(dialog)) {
      ui().toast("The composer already has posts. Undo the last fill or clear it, then pick the draft again.", { isError: true });
      return;
    }
    filling.add(dialog);
    try {
      await fillCompose(dialog, draft, mode);
    } catch (e) {
      console.warn(LOG, "fill failed:", e);
      ui().toast(`Couldn't fill the draft: ${e.message}`, { isError: true });
    } finally {
      filling.delete(dialog);
    }
  }

  function removeBanner(dialog) {
    dialog.querySelectorAll(`[${FLAG}="banner"]`).forEach((b) => b.remove());
  }

  /**
   * Re-checks the composer every second while the banner is up and says
   * whether x.com's Post button is good to go, or what holds it back.
   */
  function watchReadiness(dialog, banner, health, plan) {
    const { h } = ui();
    let last = "";
    const tick = () => {
      if (!banner.isConnected || !dialog.isConnected) { clearInterval(timer); return; }
      const { ready, issues } = core.composerIssues(ed().readComposer(dialog), plan);
      const key = JSON.stringify([ready, issues]);
      if (key === last) return;
      last = key;
      health.textContent = "";
      health.classList.toggle("orc-xd-health-ready", ready);
      if (ready) {
        health.appendChild(h("div", null, "Ready: every post matches the draft. Press Post when you are."));
        return;
      }
      for (const issue of issues) {
        health.appendChild(h("div", { class: issue.blocking ? "orc-xd-health-block" : null }, issue.text));
      }
    };
    const timer = setInterval(tick, 1000);
    tick();
  }

  async function fillCompose(dialog, draft, mode) {
    const { h, icons, fileStatusList } = ui();
    const E = ed();
    const plan = core.buildFillPlan(draft, { mode });
    if (!plan.steps.length) throw new Error("nothing left to post in this draft");

    const files = plan.steps.flatMap((s) => s.media.map((m) => ({ key: m.id, label: m.name })));
    const status = fileStatusList(files);
    const filled = [];
    const undoBtn = h("button", { type: "button", class: "orc-xd-link", onClick: () => undo(dialog, filled) }, "Undo");
    const step = h("div", { class: "orc-xd-step" }, files.length ? "Fetching media from Orchestrator…" : "");
    const health = h("div", { class: "orc-xd-health" });
    const banner = h("div", { class: "orc-xd-banner", [FLAG]: "banner" },
      h("div", { class: "orc-xd-banner-line" },
        icons.check({ size: 16, stroke: "#F2A93B" }),
        h("span", { class: "orc-xd-banner-text" }, "Filling from ", h("b", null, plan.title), ` · ${plan.summary}`),
        undoBtn),
      step,
      files.length ? status.el : null,
      health);
    const say = (msg) => { step.textContent = msg; };
    removeBanner(dialog);
    const first = E.editorAt(dialog, 0);
    const cell0 = first && E.postCell(first, dialog);
    if (cell0 && cell0.parentNode) cell0.parentNode.insertBefore(banner, cell0);
    else dialog.insertBefore(banner, dialog.firstChild);

    // Download everything first so the composer is filled in one go.
    const fileByID = new Map();
    for (const step of plan.steps) {
      for (const m of step.media) {
        status.set(m.id, "fetching", 0);
        try {
          fileByID.set(m.id, await client().fetchMediaFile(plan.draftId, m, (f) => status.set(m.id, "fetching", f)));
          status.set(m.id, "ready");
        } catch (e) {
          status.set(m.id, `failed: ${e.message}`);
        }
      }
    }

    const text = banner.querySelector(".orc-xd-banner-text");
    const of = plan.steps.length > 1 ? ` of ${plan.steps.length}` : "";
    let current = null;
    try {
      for (const s of plan.steps) {
        current = s;
        say(`Post ${s.slot + 1}${of}: writing the text…`);
        const el = s.slot === 0 ? E.editorAt(dialog, 0) : await E.ensureSlot(dialog, s.slot);
        const before = E.readText(el);
        await E.clearText(el);
        const how = await E.insertText(el, s.text);
        console.log(LOG, `post ${s.number}: text via ${how}`);
        filled.push({ slot: s.slot, before });
        const stepFiles = s.media.map((m) => fileByID.get(m.id)).filter(Boolean);
        if (stepFiles.length) {
          say(`Post ${s.slot + 1}${of}: attaching ${s.media.map((m) => m.name).join(", ")}…`);
          s.media.forEach((m) => fileByID.has(m.id) && status.set(m.id, "attaching"));
          try {
            const result = await E.attachFiles(el, stepFiles, dialog, (st) => {
              if (st === "uploading") say(`Post ${s.slot + 1}${of}: x.com is uploading the media…`);
              s.media.forEach((m) => status.set(m.id, st));
            });
            s.media.forEach((m) => fileByID.has(m.id) && status.set(m.id, result === "unconfirmed" ? "no preview yet (check the post)" : result));
          } catch (e) {
            s.media.forEach((m) => status.set(m.id, `failed: ${e.message}`));
          }
        }
      }
    } catch (e) {
      text.textContent = "";
      text.append("Stopped filling ", h("b", null, plan.title), current ? ` at post ${current.slot + 1}${of}` : "");
      say(e.message);
      banner.classList.add("orc-xd-banner-error");
      watchReadiness(dialog, banner, health, plan);
      throw e;
    }

    text.textContent = "";
    text.append("Filled from ", h("b", null, plan.title), ` · ${plan.summary}`);
    say("");
    watchReadiness(dialog, banner, health, plan);
    ns.xDraftsPosted.arm(plan);
  }

  async function undo(dialog, filled) {
    const E = ed();
    for (const f of filled.slice().reverse()) {
      const el = E.editorAt(dialog, f.slot);
      if (!el) continue;
      await E.removeMediaIn(E.postCell(el, dialog));
      await E.clearText(el);
      if (f.before.trim()) await E.insertText(el, f.before);
      if (f.slot > 0) {
        const remove = E.postCell(el, dialog).querySelector(E.XD_SELECTORS.removePost);
        if (remove) remove.click();
      }
    }
    removeBanner(dialog);
    ns.xDraftsPosted.disarm();
  }

  // -- Scan + hotkey -----------------------------------------------------

  function composeDialogs() {
    return Array.from(document.querySelectorAll(ed().XD_SELECTORS.dialog)).filter((d) => ed().isComposeDialog(d));
  }

  function scan() {
    for (const d of composeDialogs()) inject(d);
    if (picker && !document.body.contains(picker.button)) closePicker();
  }

  function onKey(e) {
    if (!e.altKey || e.code !== "KeyD" || e.metaKey || e.ctrlKey) return;
    const dialog = composeDialogs()[0];
    if (!dialog) return;
    const btn = dialog.querySelector(`[${FLAG}="button"]`);
    if (!btn) return;
    e.preventDefault();
    e.stopPropagation();
    togglePicker(dialog, btn);
  }

  function start() {
    document.addEventListener("keydown", onKey, true);
    document.addEventListener("orc-xdrafts-changed", () => client().invalidate());
  }

  ns.xDraftsCompose = { scan, start, fillCompose };
})();
