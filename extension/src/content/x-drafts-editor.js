// === Orchestrator X drafts: x.com composer driver ===
// Puts text and media into x.com's own composer (the compose modal, its
// thread "+" posts, and the reply box on a post page). Every x.com
// selector lives in XD_SELECTORS so a DOM change is a one-line fix.
//
// Text: x.com's editor is a React (Draft.js) contenteditable that ignores
// direct DOM edits. We try, in order, a synthetic paste (Draft.js's paste
// handler splits lines into blocks, so multi-line text survives), then
// document.execCommand("insertText"), then a beforeinput event, and check
// the editor's text after each so a method that silently does nothing
// falls through to the next.
//
// Media: the composer's hidden <input type=file data-testid=fileInput>.
// We set its `files` from a DataTransfer and fire `change`, the same event
// x.com gets from its own file picker.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});

  const XD_SELECTORS = {
    dialog: '[role="dialog"]',
    editorSlot: (i) => `[data-testid="tweetTextarea_${i}"]`,
    anyEditor: '[data-testid^="tweetTextarea_"]',
    fileInput: 'input[data-testid="fileInput"], input[type="file"][accept*="image"]',
    addPost: '[data-testid="addButton"]',
    draftsLink: '[data-testid="unsentButton"]',
    closeButton: '[data-testid="app-bar-close"]',
    removeMedia: '[data-testid="removeMedia"], [aria-label="Remove media"]',
    // A post's media previews. Rendered for every post, where removeMedia
    // only shows on the post being edited.
    attachments: '[data-testid="attachments"]',
    attachmentItem: "img, video",
    postButton: '[data-testid="tweetButton"]',
    removePost: '[aria-label="Remove post"], [aria-label="Remove"], [data-testid="removeTweetButton"]',
    progress: '[role="progressbar"]',
    // X Article editor (x.com/compose/articles…). The body selector and the
    // header hint come from the reference workflow; the rest are UNVERIFIED
    // guesses at x.com's markup, each with a text fallback in
    // x-articles-editor.js.
    articleBody: '[data-contents="true"]',
    articleTitle: 'textarea[placeholder="Add a title"], input[placeholder="Add a title"], [contenteditable="true"][data-placeholder="Add a title"], [aria-label="Add a title"]',
    articleFileInput: 'input[type="file"]',
    articleHeaderHint: "5:2",
    // The toolbar's "Insert ⌄" button: its aria-label is "Add Media".
    articleInsertButton: '[aria-label="Add Media"], [aria-label="Insert"], [data-testid="insertButton"]',
    articleInsertText: "Insert",
    articleMenuItem: '[role="menuitem"], [role="option"], [role="menu"] [role="button"]',
    articleMediaText: "Media",
    articleApplyText: "Apply",
    articleCaption: 'textarea[placeholder*="caption" i], input[placeholder*="caption" i], [contenteditable="true"][data-placeholder*="caption" i], [aria-label*="caption" i]',
  };

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  async function waitFor(fn, timeoutMs, stepMs) {
    const deadline = Date.now() + (timeoutMs || 4000);
    for (;;) {
      const v = fn();
      if (v) return v;
      if (Date.now() > deadline) return null;
      await sleep(stepMs || 80);
    }
  }

  /** The contenteditable for `[data-testid=tweetTextarea_i]`. */
  function editable(el) {
    if (!el) return null;
    if (el.isContentEditable || el.getAttribute("contenteditable") === "true") return el;
    return el.querySelector('[contenteditable="true"]');
  }

  function editorAt(root, slot) {
    return editable((root || document).querySelector(XD_SELECTORS.editorSlot(slot)));
  }

  /** Post editors under `node`. anyEditor also matches x.com's
   *  `tweetTextarea_0_label` / `…RichTextInputContainer`, so keep only
   *  `tweetTextarea_<n>`. */
  function editorsIn(node) {
    return Array.from(node.querySelectorAll(XD_SELECTORS.anyEditor))
      .filter((e) => /^tweetTextarea_\d+$/.test(e.getAttribute("data-testid") || ""));
  }

  function editorCount(root) {
    return editorsIn(root || document).length;
  }

  function readText(el) {
    return (el && (el.innerText || el.textContent) || "").replace(/​/g, "");
  }

  function norm(s) {
    return String(s || "").replace(/\s+/g, " ").trim();
  }

  function holds(el, text) {
    const want = norm(text);
    if (!want) return true;
    const have = norm(readText(el));
    return have.includes(want.slice(0, Math.min(want.length, 60))) &&
      have.includes(want.slice(Math.max(0, want.length - 40)));
  }

  function caretToEnd(el) {
    const sel = window.getSelection();
    if (!sel) return;
    const range = document.createRange();
    range.selectNodeContents(el);
    range.collapse(false);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  /** Insert `text` at the end of an x.com editor. Returns the method used. */
  async function insertText(el, text) {
    if (!el) throw new Error("x.com's editor was not found");
    if (!text) return "none";
    el.focus();
    caretToEnd(el);
    const before = norm(readText(el));

    try {
      const dt = new DataTransfer();
      dt.setData("text/plain", text);
      el.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
    } catch (_e) { /* ClipboardEvent ctor unsupported */ }
    await sleep(80);
    if (holds(el, text)) return "paste";
    if (norm(readText(el)) !== before) return "paste-partial"; // don't double-insert

    el.focus();
    caretToEnd(el);
    try { document.execCommand("insertText", false, text); } catch (_e) { /* ignore */ }
    await sleep(80);
    if (holds(el, text)) return "execCommand";
    if (norm(readText(el)) !== before) return "execCommand-partial";

    el.dispatchEvent(new InputEvent("beforeinput", { inputType: "insertText", data: text, bubbles: true, cancelable: true }));
    await sleep(80);
    if (holds(el, text)) return "beforeinput";
    throw new Error("x.com's editor did not accept the text");
  }

  /** Clear an editor (select all + delete through the editor's own path). */
  async function clearText(el) {
    if (!el || !norm(readText(el))) return;
    el.focus();
    const sel = window.getSelection();
    const range = document.createRange();
    range.selectNodeContents(el);
    sel.removeAllRanges();
    sel.addRange(range);
    try { document.execCommand("delete", false); } catch (_e) { /* ignore */ }
    await sleep(60);
  }

  /**
   * The block that holds one post of a composer: the highest ancestor of
   * the editor that contains no other post editor. Its media previews and
   * remove buttons live inside it.
   */
  function postCell(el, stopAt) {
    let node = el;
    while (node.parentElement && node.parentElement !== stopAt &&
           editorsIn(node.parentElement).length <= 1) {
      node = node.parentElement;
    }
    return node;
  }

  /** The composer's file input nearest to `el` (shared toolbar in threads). */
  function fileInputFor(el, root) {
    let node = el;
    while (node && node !== document.body) {
      const input = node.querySelector && node.querySelector(XD_SELECTORS.fileInput);
      if (input) return input;
      if (node === root) break;
      node = node.parentElement;
    }
    return (root || document).querySelector(XD_SELECTORS.fileInput);
  }

  function mediaCount(cell) {
    if (!cell) return 0;
    let n = 0;
    for (const a of cell.querySelectorAll(XD_SELECTORS.attachments)) n += a.querySelectorAll(XD_SELECTORS.attachmentItem).length;
    return n || cell.querySelectorAll(XD_SELECTORS.removeMedia).length;
  }

  function uploading(cell) {
    return !!(cell && Array.from(cell.querySelectorAll(XD_SELECTORS.attachments))
      .some((a) => a.querySelector(XD_SELECTORS.progress)));
  }

  /** What the composer shows, for xDraftsCore.composerIssues. */
  function readComposer(root) {
    const posts = [];
    for (let slot = 0; ; slot++) {
      const el = editorAt(root, slot);
      if (!el) break;
      const cell = postCell(el, root);
      posts.push({ text: readText(el), media: mediaCount(cell), uploading: uploading(cell) });
    }
    const btn = root.querySelector(XD_SELECTORS.postButton);
    const postEnabled = !!btn && !btn.disabled && btn.getAttribute("aria-disabled") !== "true";
    return { posts, postEnabled };
  }

  /** True when no post of the composer has text or media. */
  function composerEmpty(root) {
    return readComposer(root).posts.every((p) => !norm(p.text) && !p.media);
  }

  /**
   * Attach `files` to the post being edited. x.com attaches to the focused
   * post, so focus `el` first. Resolves to "attached" | "uploading" |
   * "unconfirmed" (no preview appeared in time).
   */
  async function attachFiles(el, files, root, onState) {
    if (!files.length) return "none";
    const input = fileInputFor(el, root);
    if (!input) throw new Error("x.com's media button was not found");
    el.focus();
    const cell = postCell(el, root);
    const before = mediaCount(cell);
    const dt = new DataTransfer();
    for (const f of files) dt.items.add(f);
    input.files = dt.files;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
    const shown = await waitFor(() => mediaCount(cell) >= before + files.length || null, 10000, 150);
    if (!shown) return "unconfirmed";
    if (onState) onState("attached");
    if (!uploading(cell)) return "attached";
    if (onState) onState("uploading");
    const done = await waitFor(() => !uploading(cell), 10 * 60 * 1000, 500);
    return done ? "attached" : "uploading";
  }

  async function removeMediaIn(cell) {
    for (const btn of Array.from(cell.querySelectorAll(XD_SELECTORS.removeMedia)).reverse()) {
      btn.click();
      await sleep(60);
    }
  }

  /**
   * Make sure the thread composer has an editor at `slot`. x.com saves the
   * post being edited when its editor loses focus; a synthetic click on
   * "+" doesn't blur it (a real mouse press does), and x.com then swaps
   * that post for an empty one. So blur first, and check the post before
   * survived.
   */
  async function ensureSlot(root, slot) {
    const existing = editorAt(root, slot);
    if (existing) return existing;
    const add = root.querySelector(XD_SELECTORS.addPost);
    if (!add) throw new Error("x.com's add-post (+) button was not found");
    const prev = editorAt(root, slot - 1);
    const prevText = norm(readText(prev));
    const focused = document.activeElement;
    if (focused && focused !== document.body && typeof focused.blur === "function") focused.blur();
    await sleep(150);
    add.click();
    const el = await waitFor(() => editorAt(root, slot), 4000);
    if (!el) throw new Error(`post ${slot + 1} editor did not appear`);
    if (prevText && !norm(readText(editorAt(root, slot - 1)))) {
      throw new Error(`x.com emptied post ${slot} when adding post ${slot + 1}`);
    }
    return el;
  }

  function isComposeDialog(dialog) {
    return !!(dialog && dialog.querySelector(XD_SELECTORS.editorSlot(0)));
  }

  ns.xDraftsEditor = {
    XD_SELECTORS, sleep, waitFor, editable, editorAt, editorCount, readText, insertText, clearText,
    postCell, fileInputFor, mediaCount, uploading, readComposer, composerEmpty, attachFiles, removeMediaIn, ensureSlot, isComposeDialog,
  };
  if (typeof module !== "undefined" && module.exports) module.exports = ns.xDraftsEditor;
})();
