// === Orchestrator X drafts: article editor bridge (page world) ===
// Runs in x.com's MAIN world (manifest "world": "MAIN") because the article
// editor is Draft.js inside React: its state lives on the React fiber, which
// an isolated content script can't see. The isolated loader
// (x-articles-compose.js) asks for one operation at a time over
// window.postMessage and gets one answer back.
//
// Every write goes through the editor's own onChange, so x.com's autosave
// stores the article: no request to x.com is made here. This is the port of
// autocraft's x-article.js snippets: find, load, caret, unmark, check
// (`snapshot` here; the comparison is x-articles-core.js's checkArticle).
// Selectors come with each request (XD_SELECTORS in x-drafts-editor.js).

(function () {
  if (window.__orcXArticleBridge) return;
  window.__orcXArticleBridge = true;

  const REQ = "orc-xa-req";
  const RES = "orc-xa-res";

  function editorRoot(sel) {
    const contents = document.querySelector(sel.articleBody);
    return contents ? contents.closest('[contenteditable="true"]') : null;
  }

  /** The fiber whose props hold editorState + onChange (3 levels above). */
  function editorFiber(sel) {
    const ed = editorRoot(sel);
    if (!ed) return null;
    const key = Object.keys(ed).find((k) => k.startsWith("__reactFiber"));
    let f = key ? ed[key] : null;
    while (f && !(f.memoizedProps && f.memoizedProps.editorState && f.memoizedProps.onChange)) f = f.return;
    return f;
  }

  function need(sel) {
    const f = editorFiber(sel);
    if (!f) throw new Error("x.com's article editor was not found (still loading?)");
    return f.memoizedProps;
  }

  function entityType(content, key) {
    try { return content.getEntity(key).getType(); } catch (_e) { return null; }
  }

  const ops = {
    find({ sel }) {
      const f = editorFiber(sel);
      if (!f) return { found: false };
      const c = f.memoizedProps.editorState.getCurrentContent();
      const sample = c.getBlockMap().find((b) => b.getCharacterList().size > 0 && b.getType() !== "atomic");
      return { found: true, blocks: c.getBlockMap().size, hasSample: !!sample };
    },

    /** Replace the whole body with `raw` ({blocks, entity_map}). */
    load({ sel, raw }) {
      const p = need(sel);
      const es = p.editorState;
      const ES = es.constructor;
      let c = es.getCurrentContent();
      const sample = c.getBlockMap().find((b) => b.getCharacterList().size > 0 && b.getType() !== "atomic");
      if (!sample) return { loaded: false, needsSample: true };
      const CB = sample.constructor;
      const List = sample.getCharacterList().constructor;
      const CM = sample.getCharacterList().first().constructor;
      const OSet = sample.getCharacterList().first().getStyle().constructor;
      const IMap = sample.getData().constructor;
      const blocks = [];
      for (const rb of raw.blocks) {
        const styles = Array.from({ length: rb.text.length }, () => []);
        for (const r of rb.inline_style_ranges || []) {
          const style = String(r.style || "Bold").toUpperCase();
          const from = Number(r.offset) || 0; // Number(): an older app sent 0/1 as false/true
          const to = from + (Number(r.length) || 0);
          for (let i = from; i < to && i < rb.text.length; i++) styles[i].push(style);
        }
        let ent = null;
        if (rb.type === "atomic") {
          const v = raw.entity_map[Number(rb.entity_ranges[0].key) || 0].value;
          c = c.createEntity(v.type || "MARKDOWN", "MUTABLE", { markdown: v.data.markdown });
          ent = c.getLastCreatedEntityKey();
        }
        const chars = List(styles.map((s) => CM.create({ style: OSet(s), entity: ent })));
        blocks.push(new CB({ key: rb.key, type: rb.type, text: rb.text, characterList: chars, depth: 0, data: IMap() }));
      }
      const bm = c.getBlockMap().constructor(blocks.map((b) => [b.getKey(), b]));
      const k = blocks[0].getKey();
      const sel0 = es.getSelection().merge({ anchorKey: k, focusKey: k, anchorOffset: 0, focusOffset: 0, isBackward: false });
      const nc = c.merge({ blockMap: bm, selectionBefore: es.getSelection(), selectionAfter: sel0 });
      p.onChange(ES.push(es, nc, "insert-fragment"));
      return { loaded: true, blocks: blocks.length };
    },

    /** The title field: React-controlled input/textarea or a contenteditable. */
    title({ sel, text }) {
      const el = document.querySelector(sel.articleTitle);
      if (!el) return { set: false };
      el.focus();
      if (el.tagName === "TEXTAREA" || el.tagName === "INPUT") {
        const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        Object.getOwnPropertyDescriptor(proto, "value").set.call(el, text);
        el.dispatchEvent(new Event("input", { bubbles: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
      } else {
        const range = document.createRange();
        range.selectNodeContents(el);
        const s = getSelection();
        s.removeAllRanges();
        s.addRange(range);
        document.execCommand("insertText", false, text);
      }
      const now = el.value !== undefined && el.tagName !== "DIV" ? el.value : el.textContent;
      return { set: String(now || "").trim() === String(text).trim() };
    },

    /** Caret at the end of a marker, before Insert → Media. */
    caret({ sel, marker }) {
      const contents = document.querySelector(sel.articleBody);
      if (!contents) throw new Error("article body not found");
      const el = Array.from(contents.querySelectorAll('[data-block="true"]')).find((n) => n.textContent === marker);
      if (!el) return { placed: false };
      el.scrollIntoView({ block: "center" });
      const span = el.querySelector('[data-text="true"]');
      const node = span && span.firstChild;
      if (!node) return { placed: false };
      const r = document.createRange();
      r.setStart(node, node.length);
      r.collapse(true);
      contents.closest('[contenteditable="true"]').focus();
      const s = getSelection();
      s.removeAllRanges();
      s.addRange(r);
      return { placed: true };
    },

    /** Delete a marker block through the state, never with keys. */
    unmark({ sel, marker }) {
      const p = need(sel);
      const es = p.editorState;
      const ES = es.constructor;
      const c = es.getCurrentContent();
      const m = c.getBlocksAsArray().find((b) => b.getText() === marker);
      if (!m) return { removed: false };
      const prev = c.getKeyBefore(m.getKey()) || c.getKeyAfter(m.getKey());
      const s = es.getSelection().merge({ anchorKey: prev, focusKey: prev, anchorOffset: 0, focusOffset: 0, isBackward: false, hasFocus: false });
      const nc = c.merge({ blockMap: c.getBlockMap().delete(m.getKey()), selectionBefore: es.getSelection(), selectionAfter: s });
      p.onChange(ES.push(es, nc, "remove-range"));
      return { removed: true };
    },

    /** Every block as {type, text, entity}: what checkArticle reads. */
    snapshot({ sel }) {
      const c = need(sel).editorState.getCurrentContent();
      return c.getBlocksAsArray().map((b) => {
        const k = b.getType() === "atomic" ? b.getEntityAt(0) : null;
        return { type: b.getType(), text: b.getText(), entity: k ? entityType(c, k) : null };
      });
    },

    /** MEDIA entities in atomic blocks, and where `marker` sits. */
    media({ sel, marker }) {
      const c = need(sel).editorState.getCurrentContent();
      const bl = c.getBlocksAsArray();
      let count = 0;
      for (const b of bl) {
        const k = b.getType() === "atomic" ? b.getEntityAt(0) : null;
        if (k && entityType(c, k) === "MEDIA") count++;
      }
      let afterMarker = null;
      if (marker) {
        const i = bl.findIndex((b) => b.getText() === marker);
        if (i >= 0) {
          const next = bl.slice(i + 1).find((b) => b.getText() !== "" || b.getType() === "atomic");
          const k = next && next.getType() === "atomic" ? next.getEntityAt(0) : null;
          afterMarker = k ? entityType(c, k) : (next ? next.getType() : null);
        }
      }
      return { count, afterMarker };
    },

    /** Best effort (UNVERIFIED): the empty caption field of the image just inserted. */
    caption({ sel, text }) {
      const fields = Array.from(document.querySelectorAll(sel.articleCaption)).filter((el) => {
        const v = el.value !== undefined ? el.value : el.textContent;
        return !String(v || "").trim();
      });
      const el = fields[fields.length - 1];
      if (!el) return { set: false };
      el.focus();
      if (el.tagName === "TEXTAREA" || el.tagName === "INPUT") {
        const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        Object.getOwnPropertyDescriptor(proto, "value").set.call(el, text);
        el.dispatchEvent(new Event("input", { bubbles: true }));
      } else {
        document.execCommand("insertText", false, text);
      }
      return { set: true };
    },
  };

  window.addEventListener("message", (event) => {
    if (event.source !== window || !event.data || event.data.source !== REQ) return;
    const { id, op, args } = event.data;
    let reply;
    try {
      if (!ops[op]) throw new Error(`unknown op ${op}`);
      reply = { source: RES, id, ok: true, result: ops[op](args || {}) };
    } catch (e) {
      reply = { source: RES, id, ok: false, error: (e && e.message) || String(e) };
    }
    window.postMessage(reply, window.location.origin);
  });
})();
