// The YouTube download pill (src/content/youtube.js): where it goes in the
// watch page's action bar, that it goes there once, and what each half says
// for a job's state. The fixture mirrors YouTube's markup of 2026-10
// (ytd-watch-metadata → #top-level-buttons-computed holding the like /
// dislike pill and Share); when YouTube moves the bar, SELECTORS in the
// script is the one fix point.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const { JSDOM } = require("jsdom");

const WATCH_PAGE = `
  <ytd-app><ytd-watch-flexy><ytd-watch-metadata>
    <div id="top-row"><div id="actions"><div id="actions-inner"><div id="menu">
      <ytd-menu-renderer>
        <div id="top-level-buttons-computed">
          <segmented-like-dislike-button-view-model><button aria-label="like">3.1k</button></segmented-like-dislike-button-view-model>
          <yt-button-view-model><button aria-label="Share">Share</button></yt-button-view-model>
        </div>
      </ytd-menu-renderer>
    </div></div></div></div>
  </ytd-watch-metadata></ytd-watch-flexy></ytd-app>`;

function load(url) {
  const dom = new JSDOM(`<!doctype html><html dark><body>${WATCH_PAGE}</body></html>`, { url });
  dom.window.__orcSkipAutoBoot = true;
  const saved = { window: global.window, document: global.document, location: global.location };
  global.window = dom.window;
  global.document = dom.window.document;
  global.location = dom.window.location;
  const modulePath = require.resolve("../src/content/youtube.js");
  delete require.cache[modulePath];
  const api = require(modulePath);
  const restore = () => Object.assign(global, saved);
  return { dom, api, restore };
}

test("videoId reads watch, shorts and live links, nothing else", () => {
  const { api, restore } = load("https://www.youtube.com/watch?v=abc123DEF45");
  try {
    assert.equal(api.videoId("https://www.youtube.com/watch?v=abc123DEF45&t=10s"), "abc123DEF45");
    assert.equal(api.videoId("https://www.youtube.com/shorts/xyz987ABC12"), "xyz987ABC12");
    assert.equal(api.videoId("https://www.youtube.com/live/liv3ID00001"), "liv3ID00001");
    assert.equal(api.videoId("https://www.youtube.com/"), null);
    assert.equal(api.videoId("https://www.youtube.com/@channel"), null);
    assert.equal(api.videoId("not a url"), null);
  } finally {
    restore();
  }
});

test("the pill goes first in the action bar, once, with MP3 and MP4", () => {
  const { dom, api, restore } = load("https://www.youtube.com/watch?v=abc123DEF45");
  try {
    const doc = dom.window.document;
    const pill = api.ensurePill(doc);
    assert.ok(pill);
    const bar = doc.querySelector(api.SELECTORS.actionBar);
    assert.equal(bar.firstElementChild, pill);
    const buttons = [...pill.querySelectorAll("button")];
    assert.deepEqual(buttons.map((b) => b.dataset.format), ["audio", "video"]);
    assert.deepEqual(buttons.map((b) => b.textContent), ["MP3", "MP4"]);
    assert.ok(pill.querySelector(".orc-yt-divider"));
    // No innerHTML anywhere: the icons are real SVG elements.
    assert.equal(pill.querySelectorAll("svg path").length, 2);

    // A second pass (the MutationObserver firing again) changes nothing.
    assert.equal(api.ensurePill(doc), pill);
    assert.equal(doc.querySelectorAll(`#${api.PILL_ID}`).length, 1);

    // YouTube re-rendering the bar drops the pill: it comes back, first.
    pill.remove();
    const again = api.ensurePill(doc);
    assert.equal(bar.firstElementChild, again);
  } finally {
    restore();
  }
});

test("off a video page there is no pill", () => {
  const { dom, api, restore } = load("https://www.youtube.com/feed/subscriptions");
  try {
    assert.equal(api.ensurePill(dom.window.document), null);
    assert.equal(dom.window.document.getElementById(api.PILL_ID), null);
  } finally {
    restore();
  }
});

test("each half says what its job is doing", () => {
  const { api, restore } = load("https://www.youtube.com/watch?v=abc123DEF45");
  try {
    assert.deepEqual(api.labelFor(null, "MP3"), { text: "MP3", busy: false, icon: "download" });
    assert.equal(api.labelFor({ state: "installing" }, "MP3").text, "Preparing…");
    const downloading = api.labelFor({ state: "downloading", progress: 0.424 }, "MP4");
    assert.deepEqual([downloading.text, downloading.busy], ["42%", true]);
    // 100% downloaded is not saved yet: ffmpeg still converts / merges.
    assert.equal(api.labelFor({ state: "downloading", progress: 1 }, "MP3").text, "99%");
    assert.equal(api.labelFor({ state: "converting" }, "MP3").text, "Converting…");
    assert.equal(api.labelFor({ state: "converting" }, "MP4").text, "Merging…");
    assert.deepEqual(api.labelFor({ state: "done" }, "MP3"), { text: "Saved", busy: false, icon: "check" });
    assert.equal(api.labelFor({ state: "failed" }, "MP3").failed, true);
    assert.equal(api.labelFor({ state: "gone" }, "MP3").text, "MP3");
  } finally {
    restore();
  }
});
