// === Orchestrator X drafts: article editor driver (isolated world) ===
// Talks to the page-world bridge (src/page/x-article-bridge.js) for the
// editor's Draft.js state, and drives the DOM for what only x.com's UI can
// do: the header image's file input and its "Edit media" Apply, and
// Insert → Media for each inline image. Files go in through the inputs'
// `files` (DataTransfer) + `change`, so no native file dialog opens.
// Selectors: XD_SELECTORS (x-drafts-editor.js).

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const ed = () => ns.xDraftsEditor;
  const REQ = "orc-xa-req";
  const RES = "orc-xa-res";

  /** XD_SELECTORS minus its functions (postMessage can't clone them). */
  function selectors() {
    const out = {};
    for (const [k, v] of Object.entries(ed().XD_SELECTORS)) if (typeof v === "string") out[k] = v;
    return out;
  }

  let seq = 0;
  const waiting = new Map();

  window.addEventListener("message", (event) => {
    if (event.source !== window || !event.data || event.data.source !== RES) return;
    const w = waiting.get(event.data.id);
    if (!w) return;
    waiting.delete(event.data.id);
    clearTimeout(w.timer);
    if (event.data.ok) w.resolve(event.data.result);
    else w.reject(new Error(event.data.error || "bridge error"));
  });

  /** One bridge operation; rejects after `timeoutMs` without an answer. */
  function bridge(op, args, timeoutMs) {
    return new Promise((resolve, reject) => {
      const id = `xa${++seq}`;
      const timer = setTimeout(() => {
        waiting.delete(id);
        reject(new Error(`the article bridge did not answer ${op} (extension page script not loaded?)`));
      }, timeoutMs || 5000);
      waiting.set(id, { resolve, reject, timer });
      window.postMessage({ source: REQ, id, op, args: Object.assign({ sel: selectors() }, args || {}) }, window.location.origin);
    });
  }

  /** Wait until the editor is mounted. */
  async function findEditor(timeoutMs) {
    const E = ed();
    const deadline = Date.now() + (timeoutMs || 10000);
    for (;;) {
      const r = await bridge("find").catch(() => ({ found: false }));
      if (r.found) return r;
      if (Date.now() > deadline) throw new Error("x.com's article editor did not load");
      await E.sleep(400);
    }
  }

  function bodyEditable() {
    const contents = document.querySelector(ed().XD_SELECTORS.articleBody);
    return contents ? contents.closest('[contenteditable="true"]') : null;
  }

  /**
   * Load the body. The bridge copies its block classes from a non-empty
   * text block, so an empty body first gets one word typed through the
   * editor's own input path.
   */
  async function loadBody(raw) {
    let r = await bridge("load", { raw });
    if (r.needsSample) {
      const el = bodyEditable();
      if (!el) throw new Error("the article body was not found");
      await ed().insertText(el, "Orchestrator");
      // x.com hands the typed word to the editor's props a beat later;
      // until then the bridge still sees an empty body.
      const deadline = Date.now() + 5000;
      do {
        await ed().sleep(300);
        r = await bridge("load", { raw });
      } while (r.needsSample && Date.now() < deadline);
    }
    if (!r.loaded) throw new Error("the editor did not take the body (type a word into the body, then pick the draft again)");
    return r;
  }

  // -- DOM helpers ---------------------------------------------------------

  function label(el) {
    return ((el.getAttribute && el.getAttribute("aria-label")) || el.textContent || "").trim();
  }

  /** Elements matching `selector` whose aria-label or visible text is `text`. */
  function byText(root, selector, text) {
    return Array.from((root || document).querySelectorAll(selector))
      .filter((el) => label(el) === text || (el.textContent || "").trim() === text);
  }

  function setFiles(input, files) {
    const dt = new DataTransfer();
    for (const f of files) dt.items.add(f);
    input.files = dt.files;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  }

  /**
   * The header slot's file input: the one (outside any dialog) whose
   * surroundings say "5:2" (x.com: "We recommend an image with a 5:2
   * aspect ratio"). Two file inputs exist; never take the inline one.
   */
  function headerInput() {
    const S = ed().XD_SELECTORS;
    const inputs = Array.from(document.querySelectorAll(S.articleFileInput)).filter((i) => !i.closest(S.dialog));
    for (const input of inputs) {
      let node = input.parentElement;
      for (let depth = 0; node && depth < 8; depth++, node = node.parentElement) {
        if ((node.textContent || "").includes(S.articleHeaderHint)) return input;
      }
    }
    return null;
  }

  /** Click "Apply" in x.com's "Edit media" dialog once it shows. */
  async function applyEditMedia(timeoutMs) {
    const E = ed();
    const S = E.XD_SELECTORS;
    const button = await E.waitFor(() => {
      for (const d of document.querySelectorAll(S.dialog)) {
        const b = byText(d, 'button, [role="button"]', S.articleApplyText)[0];
        if (b) return b;
      }
      return null;
    }, timeoutMs || 15000, 200);
    if (!button) return false;
    button.click();
    await E.waitFor(() => !document.body.contains(button) || null, 15000, 200);
    return true;
  }

  async function uploadHeader(file) {
    const input = headerInput();
    // A header that's already set replaces the slot; reloading a draft
    // keeps it (md2draft's flow: "the header image stays").
    if (!input) throw new Error("the header image slot (5:2) was not found; an existing header stays, replace it by hand if needed");
    setFiles(input, [file]);
    return (await applyEditMedia()) ? "applied" : "uploaded (no Edit media dialog seen; check it)";
  }

  /** Insert → Media, then the dialog's file input. */
  async function openInsertMedia() {
    const E = ed();
    const S = E.XD_SELECTORS;
    const insert = document.querySelector(S.articleInsertButton) ||
      byText(document, 'button, [role="button"]', S.articleInsertText)[0];
    if (!insert) throw new Error("the editor's Insert button was not found");
    insert.click();
    const item = await E.waitFor(() => byText(document, S.articleMenuItem, S.articleMediaText)[0] ||
      byText(document, '[role="menu"] *', S.articleMediaText)[0], 4000, 100);
    if (!item) throw new Error("Insert → Media was not found");
    item.click();
    const input = await E.waitFor(() => {
      for (const d of document.querySelectorAll(S.dialog)) {
        const i = d.querySelector(S.articleFileInput);
        if (i) return i;
      }
      return null;
    }, 6000, 150);
    if (!input) throw new Error("the Insert media dialog's file input was not found");
    return input;
  }

  /**
   * Upload one inline image at its marker and remove the marker through
   * the state. Resolves to {placed, captioned}; `placed` false means the
   * image landed somewhere other than right after the marker.
   */
  async function insertImage(image, file) {
    const E = ed();
    const before = await bridge("media", { marker: image.marker });
    const caret = await bridge("caret", { marker: image.marker });
    if (!caret.placed) throw new Error(`marker ${image.marker} is not in the editor`);
    const input = await openInsertMedia();
    setFiles(input, [file]);
    let after = null;
    const deadline = Date.now() + 120000;
    while (Date.now() < deadline) {
      await E.sleep(500);
      after = await bridge("media", { marker: image.marker }).catch(() => null);
      if (after && after.count > before.count) break;
    }
    if (!after || after.count <= before.count) throw new Error("the image did not appear in the editor within 2 minutes");
    let captioned = false;
    if (image.alt) captioned = !!(await bridge("caption", { text: image.alt }).catch(() => ({ set: false }))).set;
    const placed = after.afterMarker === "MEDIA";
    await bridge("unmark", { marker: image.marker });
    return { placed, captioned };
  }

  ns.xArticlesEditor = {
    bridge, findEditor, loadBody, headerInput, applyEditMedia, uploadHeader, openInsertMedia, insertImage, byText, setFiles,
  };
  if (typeof module !== "undefined" && module.exports) module.exports = ns.xArticlesEditor;
})();
