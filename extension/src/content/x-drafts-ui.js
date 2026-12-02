// === Orchestrator X drafts: shared UI bits ===
// Element builder, icons, the per-file status list and the toast. Styles
// are in src/styles/x-drafts.css (every class is `orc-xd-*`, amber accent
// #F2A93B with #1A1206 text); nothing here restyles x.com's own UI.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});

  /** h("div", {class, onClick, …}, children…) */
  function h(tag, attrs, ...children) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === null || v === undefined || v === false) continue;
      if (k === "class") el.className = v;
      else if (k === "style") el.style.cssText = v;
      else if (k.startsWith("on") && typeof v === "function") el.addEventListener(k.slice(2).toLowerCase(), v);
      else el.setAttribute(k, v === true ? "" : String(v));
    }
    for (const c of children.flat()) {
      if (c === null || c === undefined || c === false) continue;
      el.appendChild(typeof c === "string" || typeof c === "number" ? document.createTextNode(String(c)) : c);
    }
    return el;
  }

  // Built with createElementNS (no innerHTML): x.com may enforce Trusted
  // Types on HTML sinks.
  function svg(shapes, opts) {
    const o = opts || {};
    const s = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    s.setAttribute("width", o.size || 16);
    s.setAttribute("height", o.size || 16);
    s.setAttribute("viewBox", "0 0 24 24");
    s.setAttribute("fill", "none");
    s.setAttribute("stroke", o.stroke || "currentColor");
    s.setAttribute("stroke-width", "2");
    s.setAttribute("stroke-linecap", "round");
    s.setAttribute("stroke-linejoin", "round");
    s.setAttribute("aria-hidden", "true");
    for (const [tag, attrs] of shapes) {
      const child = document.createElementNS("http://www.w3.org/2000/svg", tag);
      for (const [k, v] of Object.entries(attrs)) child.setAttribute(k, v);
      s.appendChild(child);
    }
    return s;
  }

  const icons = {
    thread: (o) => svg([
      ["circle", { cx: 6, cy: 6, r: 2.5 }], ["circle", { cx: 18, cy: 12, r: 2.5 }], ["circle", { cx: 6, cy: 18, r: 2.5 }],
      ["path", { d: "M8.5 6h3a3 3 0 0 1 3 3M8.5 18h3a3 3 0 0 0 3-3" }],
    ], o),
    check: (o) => svg([["path", { d: "M20 6L9 17l-5-5" }]], o),
    search: (o) => svg([["circle", { cx: 11, cy: 11, r: 7 }], ["path", { d: "M20 20l-4-4" }]], o),
  };

  /**
   * Per-file status rows: name · status, with a bar while fetching or
   * uploading. `set(key, status, fraction?)` updates one row.
   */
  function fileStatusList(files) {
    const rows = new Map();
    const root = h("div", { class: "orc-xd-files" });
    for (const f of files) {
      const label = h("span", { class: "orc-xd-file-status" }, "waiting");
      const fill = h("div", { class: "orc-xd-bar-fill", style: "width: 0%" });
      const bar = h("div", { class: "orc-xd-bar", hidden: true }, fill);
      const row = h("div", { class: "orc-xd-file" },
        h("div", { class: "orc-xd-file-line" }, h("span", { class: "orc-xd-file-name" }, f.label), " · ", label), bar);
      rows.set(f.key, { row, label, bar, fill });
      root.appendChild(row);
    }
    return {
      el: root,
      set(key, status, fraction) {
        const r = rows.get(key);
        if (!r) return;
        const pct = typeof fraction === "number" ? Math.round(fraction * 100) : null;
        r.label.textContent = pct !== null && status !== "attached" ? `${status} ${pct}%` : status;
        r.row.classList.toggle("orc-xd-file-failed", status.startsWith("failed"));
        const showBar = pct !== null && (status === "fetching" || status === "uploading");
        r.bar.hidden = !showBar;
        if (showBar) r.fill.style.width = `${pct}%`;
      },
    };
  }

  let toastTimer = null;

  /** Bottom-right toast with an optional action link. */
  function toast(message, opts) {
    const o = opts || {};
    document.querySelectorAll(".orc-xd-toast").forEach((el) => el.remove());
    if (toastTimer) clearTimeout(toastTimer);
    const el = h("div", { class: `orc-xd-toast${o.isError ? " orc-xd-toast-error" : ""}`, role: "status" },
      icons.thread({ size: 16 }),
      h("span", null, message),
      o.actionLabel ? h("a", { class: "orc-xd-toast-action", href: o.actionHref || "#", onClick: (e) => {
        if (o.onAction) { e.preventDefault(); o.onAction(); }
        el.remove();
      } }, o.actionLabel) : null);
    document.body.appendChild(el);
    toastTimer = setTimeout(() => el.remove(), o.duration || (o.actionLabel ? 12000 : 4000));
  }

  ns.xDraftsUI = { h, icons, fileStatusList, toast };
})();
