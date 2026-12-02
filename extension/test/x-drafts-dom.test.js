// jsdom tests for the X drafts DOM side: the compose-modal button lands
// next to x.com's "Drafts" link, the composer helpers find each post's
// block and the shared file input, and the background relay routes media
// chunks over one native port (FIFO) and everything else one-shot.
//
// What jsdom can't prove: x.com's React editor accepting the synthetic
// paste / execCommand, and x.com uploading files set on its input. Those
// need a live x.com session (see the X drafts CLAUDE.md).

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs");
const vm = require("node:vm");
const { JSDOM } = require("jsdom");

const SRC = path.join(__dirname, "..", "src");

// A trimmed compose modal with the landmarks the scripts rely on.
const COMPOSE_HTML = `
<div role="dialog" aria-label="Compose post">
  <div class="top">
    <div class="left"><button data-testid="app-bar-close" aria-label="Close">x</button></div>
    <div class="right"><a data-testid="unsentButton" href="/compose/post/unsent/drafts">Drafts</a></div>
  </div>
  <div class="thread">
    <div class="post" id="p0">
      <label data-testid="tweetTextarea_0_label"><div data-testid="tweetTextarea_0RichTextInputContainer">
        <div class="editor-wrap"><div data-testid="tweetTextarea_0" contenteditable="true" role="textbox"></div></div>
      </div></label>
      <div class="previews"></div>
    </div>
    <div class="post" id="p1">
      <div class="editor-wrap"><div data-testid="tweetTextarea_1" contenteditable="true" role="textbox"></div></div>
    </div>
  </div>
  <div class="toolbar"><input type="file" data-testid="fileInput" accept="image/*,video/*" multiple></div>
  <button data-testid="addButton">+</button>
</div>`;

function load(dom, files, extraGlobals) {
  const ctx = dom.getInternalVMContext();
  Object.assign(dom.window, extraGlobals || {});
  for (const f of files) vm.runInContext(fs.readFileSync(path.join(SRC, f), "utf8"), ctx, { filename: f });
}

function makeDom() {
  const dom = new JSDOM(`<!doctype html><html><body>${COMPOSE_HTML}</body></html>`, {
    url: "https://x.com/compose/post",
    runScripts: "outside-only",
  });
  dom.window.__orcSkipAutoBoot = true;
  return dom;
}

const fakeChrome = (drafts) => ({
  runtime: {
    lastError: null,
    sendMessage(msg, cb) {
      if (msg.event === "x_list_drafts") cb({ ok: true, result: { drafts } });
      else cb({ ok: false, error: "unexpected " + msg.event });
    },
  },
});

test("compose button is injected before x.com's Drafts link with an open-draft count", async () => {
  const dom = makeDom();
  const drafts = [
    { id: "a", status: "draft" }, { id: "b", status: "posting" }, { id: "c", status: "posted" },
  ];
  load(dom, [
    "content/x-drafts-core.js", "content/x-drafts-client.js", "content/x-drafts-editor.js",
    "content/x-drafts-ui.js", "content/x-drafts-posted.js", "content/x-drafts-compose.js",
  ], { chrome: fakeChrome(drafts) });
  const { document } = dom.window;
  dom.window.Orchestrator.xDraftsCompose.scan();
  const btn = document.querySelector('[data-orc-xd="button"]');
  assert.ok(btn, "button injected");
  assert.equal(btn.nextElementSibling.getAttribute("data-testid"), "unsentButton");
  assert.match(btn.textContent, /Orchestrator drafts/);
  await new Promise((r) => setTimeout(r, 10));
  const badge = btn.querySelector(".orc-xd-badge");
  assert.equal(badge.textContent, "2", "posted drafts are not counted");
  assert.equal(badge.hidden, false);

  dom.window.Orchestrator.xDraftsCompose.scan();
  assert.equal(document.querySelectorAll('[data-orc-xd="button"]').length, 1, "idempotent");
});

test("composer helpers find each post's block and the shared file input", () => {
  const dom = makeDom();
  load(dom, ["content/x-drafts-editor.js"]);
  const E = dom.window.Orchestrator.xDraftsEditor;
  const { document } = dom.window;
  const dialog = document.querySelector('[role="dialog"]');
  assert.equal(E.isComposeDialog(dialog), true);
  assert.equal(E.editorCount(dialog), 2);
  const e1 = E.editorAt(dialog, 1);
  assert.equal(e1.getAttribute("data-testid"), "tweetTextarea_1");
  assert.equal(E.postCell(E.editorAt(dialog, 0), dialog).id, "p0");
  assert.equal(E.postCell(e1, dialog).id, "p1");
  assert.equal(E.fileInputFor(e1, dialog).getAttribute("data-testid"), "fileInput");
  assert.equal(E.editorAt(dialog, 2), null);
});

test("background relay: media chunks share one native port in order; other events go one-shot", async () => {
  const posted = [];
  const oneShot = [];
  let onPortMessage = null;
  let onDisconnect = null;
  let listener = null;
  const chrome = {
    runtime: {
      lastError: null,
      connectNative() {
        return {
          postMessage: (m) => posted.push(m),
          onMessage: { addListener: (fn) => { onPortMessage = fn; } },
          onDisconnect: { addListener: (fn) => { onDisconnect = fn; } },
          disconnect() {},
        };
      },
      sendNativeMessage: async (_host, m) => { oneShot.push(m); return { result: { drafts: [] } }; },
      onMessage: { addListener: (fn) => { listener = fn; } },
    },
  };
  const ctx = vm.createContext({ chrome, console: { log() {}, warn() {} }, setTimeout, clearTimeout });
  vm.runInContext(fs.readFileSync(path.join(SRC, "background-xdrafts.js"), "utf8"), ctx);

  const ask = (event, args) => new Promise((resolve) => {
    // JSON round trip: objects built inside the vm context are another realm.
    assert.equal(listener({ kind: "xdrafts", event, args }, {}, (r) => resolve(JSON.parse(JSON.stringify(r)))), true);
  });

  const a = ask("x_draft_media_chunk", { id: "xd_1", media_id: "m_1", offset: 0 });
  const b = ask("x_draft_media_chunk", { id: "xd_1", media_id: "m_1", offset: 524288 });
  assert.deepEqual(JSON.parse(JSON.stringify(posted.map((m) => [m.event, m.offset]))), [["x_draft_media_chunk", 0], ["x_draft_media_chunk", 524288]]);
  onPortMessage({ result: { offset: 0 } });
  onPortMessage({ error: "boom" });
  assert.deepEqual(await a, { ok: true, result: { offset: 0 } });
  assert.deepEqual(await b, { ok: false, error: "boom" });

  const c = ask("x_draft_media_chunk", { id: "xd_1", media_id: "m_2", offset: 0 });
  onDisconnect();
  assert.deepEqual(await c, { ok: false, error: "native host disconnected" });

  assert.deepEqual(await ask("x_list_drafts", {}), { ok: true, result: { drafts: [] } });
  assert.equal(oneShot[0].event, "x_list_drafts");
  assert.deepEqual(await ask("x_create_draft", {}), { ok: false, error: "unknown x-drafts event x_create_draft" });
  assert.equal(listener({ kind: "capture_x_post" }, {}, () => {}), false, "other messages are left to background.js");
});

test("readComposer counts every post's media previews and sees x.com's Post button state", () => {
  const dom = makeDom();
  load(dom, ["content/x-drafts-editor.js"]);
  const E = dom.window.Orchestrator.xDraftsEditor;
  const { document } = dom.window;
  const dialog = document.querySelector('[role="dialog"]');
  assert.equal(E.composerEmpty(dialog), true);
  // x.com renders previews on every post, but the remove (x) buttons only
  // on the post being edited.
  document.querySelector("#p0 .previews").innerHTML =
    '<div data-testid="attachments"><img src="blob:a"><img src="blob:b"><div role="progressbar"></div></div>';
  E.editorAt(dialog, 0).textContent = "first";
  dialog.insertAdjacentHTML("beforeend", '<button data-testid="tweetButton" aria-disabled="true" disabled>Post all</button>');
  const snap = E.readComposer(dialog);
  assert.deepEqual(JSON.parse(JSON.stringify(snap.posts.map((p) => [p.text, p.media, p.uploading]))), [["first", 2, true], ["", 0, false]]);
  assert.equal(snap.postEnabled, false);
  assert.equal(E.composerEmpty(dialog), false);
});

test("ensureSlot blurs the post being edited before pressing +", async () => {
  const dom = makeDom();
  load(dom, ["content/x-drafts-editor.js"]);
  const E = dom.window.Orchestrator.xDraftsEditor;
  const { document } = dom.window;
  const dialog = document.querySelector('[role="dialog"]');
  const e1 = E.editorAt(dialog, 1);
  e1.textContent = "second";
  e1.focus();
  let focusedAtClick = "unset";
  document.querySelector('[data-testid="addButton"]').addEventListener("click", () => {
    focusedAtClick = document.activeElement;
    document.querySelector(".thread").insertAdjacentHTML("beforeend",
      '<div class="post" id="p2"><div data-testid="tweetTextarea_2" contenteditable="true"></div></div>');
  });
  const el = await E.ensureSlot(dialog, 2);
  assert.equal(el.getAttribute("data-testid"), "tweetTextarea_2");
  assert.notEqual(focusedAtClick, e1, "the editor was blurred before the click");
});

test("ensureSlot fails loudly when x.com empties the previous post", async () => {
  const dom = makeDom();
  load(dom, ["content/x-drafts-editor.js"]);
  const E = dom.window.Orchestrator.xDraftsEditor;
  const { document } = dom.window;
  const dialog = document.querySelector('[role="dialog"]');
  E.editorAt(dialog, 1).textContent = "second";
  document.querySelector('[data-testid="addButton"]').addEventListener("click", () => {
    E.editorAt(dialog, 1).textContent = "";
    document.querySelector(".thread").insertAdjacentHTML("beforeend",
      '<div class="post" id="p2"><div data-testid="tweetTextarea_2" contenteditable="true"></div></div>');
  });
  await assert.rejects(E.ensureSlot(dialog, 2), /x.com emptied post 2 when adding post 3/);
});
