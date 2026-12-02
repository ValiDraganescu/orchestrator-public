// Photo Cam's pure logic (src/photocam/photo-cam-core.js): the crop that
// fills the frame, the size a photo streams at, the per-site choice and the
// base64 round trip photos are stored with.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const core = require("../src/photocam/photo-cam-core.js");

test("a wide photo is cropped at the sides, centred", () => {
  const r = core.coverRect(4000, 1000, 1280, 720);
  assert.equal(r.sh, 1000);
  assert.ok(Math.abs(r.sw - 1000 * 16 / 9) < 1e-6);
  assert.ok(Math.abs(r.sx - (4000 - r.sw) / 2) < 1e-6);
  assert.equal(r.sy, 0);
});

test("a portrait keeps its upper part (where the face is)", () => {
  const r = core.coverRect(1000, 2000, 1280, 720);
  assert.equal(r.sw, 1000);
  assert.ok(Math.abs(r.sh - 562.5) < 1e-6);
  assert.ok(r.sy < (2000 - r.sh) / 2, "above centre");
  assert.ok(r.sy >= 0 && r.sy + r.sh <= 2000, "inside the photo");
});

test("a crop never leaves the photo", () => {
  for (const [w, h] of [[100, 100], [100, 120], [100, 400], [1920, 1080]]) {
    const r = core.coverRect(w, h, 640, 360);
    assert.ok(r.sx >= 0 && r.sy >= 0 && r.sx + r.sw <= w + 1e-9 && r.sy + r.sh <= h + 1e-9, `${w}x${h}`);
  }
});

test("fitWithin only ever shrinks", () => {
  assert.deepEqual(core.fitWithin(4000, 3000, 1920), { w: 1920, h: 1440 });
  assert.deepEqual(core.fitWithin(800, 600, 1920), { w: 800, h: 600 });
  assert.deepEqual(core.fitWithin(1000, 4000, 240), { w: 60, h: 240 });
});

test("outputSize: the last camera's size wins", () => {
  assert.deepEqual(core.outputSize({ width: 320 }, { width: 640, height: 480 }), { width: 640, height: 480 });
});

test("outputSize: what the site asked for, in any constraint shape", () => {
  assert.deepEqual(core.outputSize({ width: { ideal: 640 }, height: { ideal: 360 } }), { width: 640, height: 360 });
  assert.deepEqual(core.outputSize({ width: { exact: 1920 } }), { width: 1920, height: 1080 });
  assert.deepEqual(core.outputSize({ height: 480, aspectRatio: 4 / 3 }), { width: 640, height: 480 });
  assert.deepEqual(core.outputSize({ width: { min: 640, max: 1280 } }), { width: 1280, height: 720 });
});

test("outputSize: 1280×720 by default, at most 1920 wide, even", () => {
  assert.deepEqual(core.outputSize(true), { width: 1280, height: 720 });
  assert.deepEqual(core.outputSize({}), { width: 1280, height: 720 });
  assert.deepEqual(core.outputSize({ width: 3840, height: 2160 }), { width: 1920, height: 1080 });
  const odd = core.outputSize({ width: 641, height: 361 });
  assert.equal(odd.width % 2, 0);
  assert.equal(odd.height % 2, 0);
});

test("choiceFor: live unless the site picked a photo that still exists", () => {
  const sites = { "https://meet.google.com": { mode: "photo", photoId: "a" } };
  assert.deepEqual(core.choiceFor(sites, "https://meet.google.com", ["a"]), { mode: "photo", photoId: "a" });
  assert.deepEqual(core.choiceFor(sites, "https://meet.google.com", ["b"]), { mode: "live", photoId: null });
  assert.deepEqual(core.choiceFor(sites, "https://zoom.us", ["a"]), { mode: "live", photoId: null });
  assert.deepEqual(core.choiceFor(null, "https://zoom.us"), { mode: "live", photoId: null });
});

test("base64 round trip, larger than one chunk", () => {
  const bytes = new Uint8Array(100000);
  for (let i = 0; i < bytes.length; i++) bytes[i] = (i * 7919) & 255;
  const b64 = core.bytesToBase64(bytes);
  assert.equal(b64, Buffer.from(bytes).toString("base64"));
  assert.deepEqual(core.base64ToBytes(b64), bytes);
});
