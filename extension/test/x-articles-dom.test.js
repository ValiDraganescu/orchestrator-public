// The article side against real Draft.js: the page-world bridge
// (src/page/x-article-bridge.js) loads raw content through a React-like
// fiber whose props hold a real EditorState + onChange, removes markers
// through the state, and its snapshot feeds checkArticle. Plus the DOM
// bits: the composer button on /compose/articles, the header file input
// next to the 5:2 hint, and the relay of x_article_mark.
//
// What this can't prove: x.com's real editor component (fiber depth,
// classes), its Insert → Media flow, the header's Edit media dialog and
// autosave. Those need a live x.com session.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs");
const vm = require("node:vm");
const { JSDOM } = require("jsdom");
const Draft = require("draft-js");
const articles = require("../src/content/x-articles-core.js");

const SRC = path.join(__dirname, "..", "src");
const FIXTURE = path.join(__dirname, "..", "..", "Tests", "OrchestratorCoreTests", "Fixtures", "x-article-release-builds.expected.json");
const SEL = {
  articleBody: '[data-contents="true"]',
  articleCaption: 'textarea[placeholder*="caption" i]',
  articleTitle: 'textarea[placeholder="Add a title"]',
};

function raw() {
  const r = JSON.parse(fs.readFileSync(FIXTURE, "utf8"));
  r.blocks.forEach((b, i) => { b.key = `o${String(i).padStart(4, "0")}`; });
  return r;
}

/** A page with an editor whose fiber holds `editorState`, like x.com's. */
function editorPage(initialText) {
  const dom = new JSDOM(`<!doctype html><html><body>
    <textarea placeholder="Add a title"></textarea>
    <div contenteditable="true" id="ed"><div data-contents="true"></div></div>
  </body></html>`, { url: "https://x.com/compose/articles", runScripts: "outside-only" });
  const content = initialText === null ? Draft.ContentState.createFromText("") : Draft.ContentState.createFromText(initialText);
  const fiber = { memoizedProps: null, return: null };
  const props = {
    editorState: Draft.EditorState.createWithContent(content),
    onChange: (es) => { props.editorState = es; },
  };
  // x.com's component sits a few fibers above the contenteditable.
  const leaf = { memoizedProps: { className: "public-DraftEditor-content" }, return: { memoizedProps: {}, return: fiber } };
  fiber.memoizedProps = props;
  dom.window.document.getElementById("ed").__reactFiber$test = leaf;
  vm.runInContext(fs.readFileSync(path.join(SRC, "page/x-article-bridge.js"), "utf8"), dom.getInternalVMContext());
  const replies = [];
  dom.window.postMessage = (m) => replies.push(m);
  let n = 0;
  const call = (op, args) => {
    const id = `t${++n}`;
    dom.window.dispatchEvent(new dom.window.MessageEvent("message", {
      data: { source: "orc-xa-req", id, op, args: Object.assign({ sel: SEL }, args || {}) },
      source: dom.window,
    }));
    const r = replies.find((x) => x.id === id);
    if (!r.ok) throw new Error(r.error);
    // JSON round trip: the result was built in the page's realm.
    return JSON.parse(JSON.stringify(r.result));
  };
  return { dom, props, call };
}

/** What x.com's Insert → Media does: a MEDIA atomic block at the caret. */
function insertMediaAfter(props, marker) {
  const es = props.editorState;
  const block = es.getCurrentContent().getBlocksAsArray().find((b) => b.getText() === marker);
  const sel = es.getSelection().merge({ anchorKey: block.getKey(), focusKey: block.getKey(), anchorOffset: marker.length, focusOffset: marker.length });
  const c = es.getCurrentContent().createEntity("MEDIA", "IMMUTABLE", { mediaItems: [] });
  const withSel = Draft.EditorState.forceSelection(Draft.EditorState.set(es, { currentContent: c }), sel);
  props.onChange(Draft.AtomicBlockUtils.insertAtomicBlock(withSel, c.getLastCreatedEntityKey(), " "));
}

test("bridge: load → insert images → unmark → check passes, on real Draft.js state", () => {
  const { props, call } = editorPage("x");
  const content = raw();
  const plan = articles.buildArticleLoadPlan({
    id: "xd_1", title: "T",
    article: { content, images: ["pipeline", "rounds", "bill"].map((name) => ({ name, alt: "", media: { id: name } })) },
  });

  assert.deepEqual(call("find"), { found: true, blocks: 1, hasSample: true });
  assert.deepEqual(call("load", { raw: content }), { loaded: true, blocks: 128 });

  const editorContent = props.editorState.getCurrentContent();
  assert.equal(editorContent.getBlocksAsArray().length, 128);
  const bold = editorContent.getBlocksAsArray().find((b) => b.getText().startsWith("4 hours 20 minutes"));
  assert.equal(bold.getInlineStyleAt(0).has("BOLD"), true, "X's `Bold` loads as the editor's BOLD");
  const code = editorContent.getBlocksAsArray().find((b) => b.getType() === "atomic");
  assert.equal(editorContent.getEntity(code.getEntityAt(0)).getType(), "MARKDOWN");
  assert.match(editorContent.getEntity(code.getEntityAt(0)).getData().markdown, /^```|^\|/);

  let r = articles.checkArticle(call("snapshot"), plan);
  assert.equal(r.report.markers, 3);
  assert.equal(r.report.ents.MARKDOWN, 18);

  for (const img of plan.images) {
    const before = call("media", { marker: img.marker });
    insertMediaAfter(props, img.marker);
    const after = call("media", { marker: img.marker });
    assert.equal(after.count, before.count + 1);
    assert.equal(after.afterMarker, "MEDIA", "the image sits right after its marker");
    assert.deepEqual(call("unmark", { marker: img.marker }), { removed: true });
  }
  assert.deepEqual(call("unmark", { marker: "[IMAGE: nope]" }), { removed: false });

  r = articles.checkArticle(call("snapshot"), plan);
  assert.deepEqual(r.problems, []);
  assert.equal(r.ok, true);
  assert.equal(r.report.ents.MEDIA, 3);
});

test("bridge: 0/1 sent as false/true (an older app's encoding) still load", () => {
  const { props, call } = editorPage("x");
  const content = raw();
  // What the app sent before AnyCodable kept NSNumbers numeric.
  const bools = (v) => (v === 0 ? false : v === 1 ? true : v);
  for (const b of content.blocks) {
    for (const r of b.inline_style_ranges || []) { r.offset = bools(r.offset); r.length = bools(r.length); }
    for (const e of b.entity_ranges || []) e.key = bools(e.key);
  }
  assert.ok(content.blocks.some((b) => (b.inline_style_ranges || []).some((r) => r.offset === false)), "fixture has a range at 0");
  assert.equal(call("load", { raw: content }).loaded, true);
  const bold = props.editorState.getCurrentContent().getBlocksAsArray().find((b) => b.getText().startsWith("4 hours 20 minutes"));
  assert.equal(bold.getInlineStyleAt(0).has("BOLD"), true);
});

test("bridge: an empty body asks for a sample block first", () => {
  const { call } = editorPage(null);
  assert.equal(call("find").hasSample, false);
  assert.deepEqual(call("load", { raw: raw() }), { loaded: false, needsSample: true });
});

test("bridge: the title goes through the field's native setter", () => {
  const { dom, call } = editorPage("x");
  let inputs = 0;
  const title = dom.window.document.querySelector("textarea");
  title.addEventListener("input", () => inputs++);
  assert.deepEqual(call("title", { text: "One Mac" }), { set: true });
  assert.equal(title.value, "One Mac");
  assert.equal(inputs, 1);
});

test("bridge: no editor is an error, not a crash", () => {
  const { dom, call } = editorPage("x");
  dom.window.document.getElementById("ed").remove();
  assert.deepEqual(call("find"), { found: false });
  assert.throws(() => call("snapshot"), /article editor was not found/);
});

// -- DOM ------------------------------------------------------------------------

function xPage(url, body) {
  const dom = new JSDOM(`<!doctype html><html><body>${body || ""}</body></html>`, { url, runScripts: "outside-only" });
  dom.window.__orcSkipAutoBoot = true;
  return dom;
}

function load(dom, files, extra) {
  Object.assign(dom.window, extra || {});
  for (const f of files) vm.runInContext(fs.readFileSync(path.join(SRC, f), "utf8"), dom.getInternalVMContext(), { filename: f });
}

const CONTENT_FILES = [
  "content/x-drafts-core.js", "content/x-drafts-client.js", "content/x-drafts-editor.js", "content/x-drafts-ui.js",
  "content/x-drafts-posted.js", "content/x-drafts-compose.js", "content/x-articles-core.js",
  "content/x-articles-editor.js", "content/x-articles-compose.js",
];

const LIST = [
  { id: "a", kind: "article", status: "draft", title: "Art" },
  { id: "b", kind: "article", status: "published", title: "Old" },
  { id: "c", kind: "thread", status: "draft", title: "Thread" },
];

const fakeChrome = () => ({
  runtime: {
    lastError: null,
    sendMessage(msg, cb) {
      if (msg.event === "x_list_drafts") cb({ ok: true, result: { drafts: LIST } });
      else cb({ ok: false, error: "unexpected " + msg.event });
    },
  },
});

test("article composer gets the amber button with the open article count; elsewhere it goes", async () => {
  const dom = xPage("https://x.com/compose/articles/edit/1975");
  load(dom, CONTENT_FILES, { chrome: fakeChrome() });
  const A = dom.window.Orchestrator.xArticlesCompose;
  A.scan();
  const btn = dom.window.document.querySelector('[data-orc-xa="button"]');
  assert.ok(btn, "button injected");
  assert.match(btn.className, /orc-xa-float/);
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(btn.querySelector(".orc-xd-badge").textContent, "1", "published articles and threads don't count");
  A.scan();
  assert.equal(dom.window.document.querySelectorAll('[data-orc-xa="button"]').length, 1, "idempotent");

  dom.reconfigure({ url: "https://x.com/home" });
  A.scan();
  assert.equal(dom.window.document.querySelector('[data-orc-xa="button"]'), null);
});

test("the post composer's button doesn't count article drafts", async () => {
  const dom = xPage("https://x.com/compose/post", `
    <div role="dialog"><a data-testid="unsentButton">Drafts</a>
      <div data-testid="tweetTextarea_0" contenteditable="true"></div></div>`);
  load(dom, CONTENT_FILES, { chrome: fakeChrome() });
  dom.window.Orchestrator.xDraftsCompose.scan();
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(dom.window.document.querySelector('[data-orc-xd="button"] .orc-xd-badge').textContent, "1");
});

test("header upload targets the file input next to the 5:2 hint, never the dialog's", () => {
  const dom = xPage("https://x.com/compose/articles", `
    <div class="cover"><div><input type="file" id="header"></div><span>We recommend an image with a 5:2 aspect ratio</span></div>
    <input type="file" id="other">
    <div role="dialog"><input type="file" id="inline"></div>`);
  load(dom, ["content/x-drafts-editor.js", "content/x-articles-editor.js"]);
  assert.equal(dom.window.Orchestrator.xArticlesEditor.headerInput().id, "header");
});

test("background relays x_article_mark", async () => {
  const oneShot = [];
  let listener = null;
  const chrome = {
    runtime: {
      lastError: null,
      sendNativeMessage: async (_host, m) => { oneShot.push(m); return { result: { draft: { id: m.id, status: m.state } } }; },
      onMessage: { addListener: (fn) => { listener = fn; } },
    },
  };
  const ctx = vm.createContext({ chrome, console: { log() {}, warn() {} }, setTimeout, clearTimeout });
  vm.runInContext(fs.readFileSync(path.join(SRC, "background-xdrafts.js"), "utf8"), ctx);
  const reply = await new Promise((resolve) => {
    listener({ kind: "xdrafts", event: "x_article_mark", args: { id: "xd_1", state: "loaded", url: "u" } }, {},
      (r) => resolve(JSON.parse(JSON.stringify(r))));
  });
  assert.deepEqual(reply, { ok: true, result: { draft: { id: "xd_1", status: "loaded" } } });
  assert.deepEqual(JSON.parse(JSON.stringify(oneShot[0])), { id: "xd_1", state: "loaded", url: "u", event: "x_article_mark" });
});

test("Insert → Media finds x.com's toolbar button (aria-label \"Add Media\", text \"Insert\") and the dialog's input", async () => {
  // Markup as x.com ships it (October 2026).
  const dom = xPage("https://x.com/compose/articles/edit/1975", `
    <input type="file" accept="image/jpeg,image/png,image/webp">
    <button role="button" aria-label="Add Media"><div><span>Insert</span></div></button>`);
  load(dom, CONTENT_FILES, { chrome: fakeChrome() });
  const { document } = dom.window;
  document.querySelector('[aria-label="Add Media"]').addEventListener("click", () => {
    document.body.insertAdjacentHTML("beforeend", '<div role="menu"><div role="menuitem">Code</div><div role="menuitem" id="media">Media</div></div>');
    document.getElementById("media").addEventListener("click", () => {
      document.body.insertAdjacentHTML("beforeend",
        '<div role="dialog"><h2>Insert</h2><input type="file" id="inline" accept="image/jpeg,video/mp4" multiple></div>');
    });
  });
  const input = await dom.window.Orchestrator.xArticlesEditor.openInsertMedia();
  assert.equal(input.id, "inline");
});
