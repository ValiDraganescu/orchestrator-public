// Vanish Cam's pure logic (src/vanish/vanish-core.js): the 🤙 classifier
// against synthetic MediaPipe hands, the hold gate, the room model's learn +
// guess, the mask helpers and the vanish transition.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const core = require("../src/vanish/vanish-core.js");

// A synthetic right hand, palm facing the camera, fingers up, in a square
// image (aspect 1). `fingers` says which are out.
function hand(fingers, opts) {
  const o = opts || {};
  const W = [0.5, 0.8];
  const P = new Array(21);
  P[0] = W;
  const add = (a, d) => [a[0] + d[0], a[1] + d[1]];
  // thumb: out to the left when extended, across the palm when folded
  P[1] = add(W, [-0.06, -0.04]);
  if (fingers.thumb) {
    P[2] = [0.39, 0.72]; P[3] = [0.34, 0.70]; P[4] = [0.29, 0.68];
  } else {
    P[2] = [0.42, 0.72]; P[3] = [0.46, 0.68]; P[4] = [0.5, 0.67];
  }
  const mcps = { index: [0.45, 0.62], middle: [0.5, 0.6], ring: [0.55, 0.62], pinky: [0.6, 0.66] };
  const base = { index: 5, middle: 9, ring: 13, pinky: 17 };
  for (const name of ["index", "middle", "ring", "pinky"]) {
    const i = base[name];
    const mcp = mcps[name];
    const dir = name === "pinky" ? [0.37, -0.93] : [0, -1];
    P[i] = mcp;
    if (fingers[name]) {
      P[i + 1] = add(mcp, [dir[0] * 0.06, dir[1] * 0.06]);
      P[i + 2] = add(P[i + 1], [dir[0] * 0.05, dir[1] * 0.05]);
      P[i + 3] = add(P[i + 2], [dir[0] * 0.04, dir[1] * 0.04]);
    } else {
      P[i + 1] = add(mcp, [0, -0.05]);
      P[i + 2] = add(P[i + 1], [0.005, 0.035]);
      P[i + 3] = add(P[i + 2], [0.0, 0.03]);
    }
  }
  const rot = o.rotate || 0;
  const aspect = o.aspect || 1;
  return P.map(([x, y]) => {
    // rotate around the wrist, then squash x for a wide image
    const dx = x - W[0], dy = y - W[1];
    const rx = W[0] + dx * Math.cos(rot) - dy * Math.sin(rot);
    const ry = W[1] + dx * Math.sin(rot) + dy * Math.cos(rot);
    return { x: 0.5 + (rx - 0.5) / aspect, y: ry, z: 0 };
  });
}

const SHAKA = { thumb: true, pinky: true };

test("🤙 is a shaka", () => {
  assert.equal(core.isShaka(hand(SHAKA), 1), true);
});

test("🤙 still counts tilted sideways and in a 16:9 frame", () => {
  assert.equal(core.isShaka(hand(SHAKA, { rotate: Math.PI / 2 }), 1), true);
  assert.equal(core.isShaka(hand(SHAKA, { rotate: -0.6, aspect: 16 / 9 }), 16 / 9), true);
});

test("other hands are not a shaka", () => {
  const cases = {
    fist: {},
    open: { thumb: true, index: true, middle: true, ring: true, pinky: true },
    peace: { index: true, middle: true },
    rock: { index: true, pinky: true },
    rockWithThumb: { thumb: true, index: true, pinky: true },
    thumbsUp: { thumb: true },
    pinkyOnly: { pinky: true },
    three: { thumb: true, ring: true, pinky: true },
  };
  for (const [name, f] of Object.entries(cases)) {
    assert.equal(core.isShaka(hand(f), 1), false, name);
  }
});

// The builder's thumb points left and a little up; turning the hand 60°
// clockwise stands it straight up (👍), fingers curled sideways.
const UP = Math.PI / 3;

test("👍 is a thumbs up, tilted a little and in a 16:9 frame too", () => {
  assert.equal(core.isThumbsUp(hand({ thumb: true }, { rotate: UP }), 1), true);
  assert.equal(core.isThumbsUp(hand({ thumb: true }, { rotate: UP + 0.35 }), 1), true);
  assert.equal(core.isThumbsUp(hand({ thumb: true }, { rotate: UP - 0.3, aspect: 16 / 9 }), 16 / 9), true);
});

test("thumbs down, sideways thumbs and other hands are not a thumbs up", () => {
  assert.equal(core.isThumbsUp(hand({ thumb: true }, { rotate: UP + Math.PI }), 1), false, "thumbs down");
  assert.equal(core.isThumbsUp(hand({ thumb: true }, { rotate: UP - Math.PI / 2 }), 1), false, "sideways");
  assert.equal(core.isThumbsUp(hand({}, { rotate: UP }), 1), false, "fist");
  assert.equal(core.isThumbsUp(hand(SHAKA, { rotate: UP }), 1), false, "shaka");
  assert.equal(core.isThumbsUp(hand({ thumb: true, index: true }, { rotate: UP }), 1), false, "L");
  assert.equal(core.isThumbsUp(hand({ thumb: true, index: true, middle: true, ring: true, pinky: true }, { rotate: UP }), 1), false, "open");
  assert.equal(core.isThumbsUp(null, 1), false);
});

test("a thumbs up is not a shaka and a shaka is not a thumbs up", () => {
  assert.equal(core.isShaka(hand({ thumb: true }, { rotate: UP }), 1), false);
  assert.equal(core.isThumbsUp(hand(SHAKA), 1), false);
});

const OPEN = { thumb: true, index: true, middle: true, ring: true, pinky: true };

test("✋ an open palm held up counts, thumb out or in, a little tilted", () => {
  assert.equal(core.isOpenPalm(hand(OPEN), 1), true);
  assert.equal(core.isOpenPalm(hand({ ...OPEN, thumb: false }), 1), true);
  assert.equal(core.isOpenPalm(hand(OPEN, { rotate: 0.4 }), 1), true);
  assert.equal(core.isOpenPalm(hand(OPEN, { rotate: -0.5, aspect: 16 / 9 }), 16 / 9), true);
});

test("a sideways or upside-down hand, a fist, ✌️, 🤙 and 👍 are not an open palm", () => {
  assert.equal(core.isOpenPalm(hand(OPEN, { rotate: Math.PI / 2 }), 1), false, "sideways");
  assert.equal(core.isOpenPalm(hand(OPEN, { rotate: Math.PI }), 1), false, "upside down");
  assert.equal(core.isOpenPalm(hand({}), 1), false, "fist");
  assert.equal(core.isOpenPalm(hand({ index: true, middle: true }), 1), false, "peace");
  assert.equal(core.isOpenPalm(hand(SHAKA), 1), false, "shaka");
  assert.equal(core.isOpenPalm(hand({ thumb: true }, { rotate: UP }), 1), false, "thumbs up");
  assert.equal(core.isOpenPalm(null, 1), false);
});

test("an open palm is neither a shaka nor a thumbs up", () => {
  assert.equal(core.isShaka(hand(OPEN), 1), false);
  assert.equal(core.isThumbsUp(hand(OPEN), 1), false);
});

// A bye wave: an open hand swinging side to side, sampled ~10×/s.
function waveSamples(opts) {
  const o = opts || {};
  const out = [];
  const period = o.period ?? 500; // ms per full left-right-left swing
  const amp = o.amp ?? 0.08;      // image units (palm ≈ 0.2)
  for (let t = 0; t <= (o.ms ?? 1600); t += o.every ?? 100) {
    const dx = amp * Math.sin((2 * Math.PI * t) / period);
    const tilt = 0.4 * Math.sin((2 * Math.PI * t) / period);
    const lm = hand(OPEN, { rotate: tilt }).map((p) => ({ ...p, x: p.x + dx }));
    out.push({ t, lm });
  }
  return out;
}

test("👋 a hand waving bye is seen as a wave within about a second", () => {
  const w = new core.WaveDetector();
  let firedAt = null;
  for (const { t, lm } of waveSamples()) {
    if (w.update(core.wavingHand(lm, 1), t) && firedAt === null) firedAt = t;
  }
  assert.ok(firedAt !== null && firedAt <= 1000, `fired at ${firedAt}`);
});

test("a raised hand held still, a small jitter or a slow drift is not a wave", () => {
  const still = new core.WaveDetector();
  for (let t = 0; t < 3000; t += 100) assert.equal(still.update(core.wavingHand(hand(OPEN), 1), t), false);
  const jitter = new core.WaveDetector();
  for (const { t, lm } of waveSamples({ amp: 0.015, ms: 3000 })) assert.equal(jitter.update(core.wavingHand(lm, 1), t), false);
  const drift = new core.WaveDetector();
  for (let t = 0; t < 3000; t += 100) {
    const lm = hand(OPEN).map((p) => ({ ...p, x: p.x + t / 20000 }));
    assert.equal(drift.update(core.wavingHand(lm, 1), t), false);
  }
});

test("a fist swinging is not a wave; losing the hand mid-wave starts over", () => {
  const fist = new core.WaveDetector();
  for (const { t, lm } of waveSamples()) {
    const f = hand({}).map((p, i) => ({ ...p, x: p.x + (lm[i].x - hand(OPEN)[i].x) }));
    assert.equal(fist.update(core.wavingHand(f, 1), t), false);
  }
  const w = new core.WaveDetector();
  const s = waveSamples({ period: 800 });
  // one swing, then the hand is gone 500 ms, then one more swing: never two turns together
  for (const { t, lm } of s) {
    const gone = t > 450 && t < 950;
    assert.equal(w.update(gone ? null : core.wavingHand(lm, 1), t), false, `t=${t}`);
    if (t > 1200) break;
  }
});

test("the gate fires on a wave once and stays shut while the hand keeps waving", () => {
  const g = new core.GestureGate({ cooldownMs: 2500 });
  assert.equal(g.trigger(0), true);
  // still waving for 4 s: hand up (busy) but no hold gesture seen
  for (let t = 100; t < 4000; t += 100) {
    g.update(false, t, true);
    assert.equal(g.trigger(t), false, `t=${t}`);
  }
  // hand down 500 ms → armed again
  g.update(false, 4100, false);
  g.update(false, 4600, false);
  assert.equal(g.trigger(4700), true);
});

test("missing or short landmark lists are not a shaka", () => {
  assert.equal(core.isShaka(null, 1), false);
  assert.equal(core.isShaka([], 1), false);
});

test("the gate fires after a ~600 ms hold, once", () => {
  const g = new core.GestureGate();
  assert.equal(g.update(true, 0).fired, false);
  assert.ok(Math.abs(g.update(true, 300).hold - 0.5) < 1e-9);
  assert.equal(g.update(true, 600).fired, true);
  // still holding: nothing more
  for (let t = 700; t < 5000; t += 100) assert.equal(g.update(true, t).fired, false);
});

test("the gate re-arms after the hand drops and the cooldown passes", () => {
  const g = new core.GestureGate();
  g.update(true, 0);
  assert.equal(g.update(true, 600).fired, true);
  g.update(false, 700);
  g.update(false, 1100); // released 500 ms, but cooldown (1500) not yet
  assert.equal(g.update(true, 1200).fired, false);
  g.update(false, 1300);
  g.update(false, 2200); // released and cooled down → armed
  g.update(true, 2300);
  assert.equal(g.update(true, 2950).fired, true);
});

test("a dropped detection shorter than the gap keeps the hold", () => {
  const g = new core.GestureGate();
  g.update(true, 0);
  g.update(true, 100);
  g.update(false, 200);
  assert.equal(g.update(true, 300).fired, false); // missed 100 ms < 250: hold continues
  assert.equal(g.update(true, 600).fired, true);
});

test("a long drop resets the hold", () => {
  const g = new core.GestureGate();
  g.update(true, 0);
  g.update(true, 300);
  g.update(false, 400);
  g.update(false, 700); // missed 300 ms: hold gone
  assert.equal(g.update(true, 800).fired, false);
  assert.equal(g.update(true, 1300).fired, false);
  assert.equal(g.update(true, 1400).fired, true);
});

test("a pause in sampling is not a miss", () => {
  const g = new core.GestureGate();
  g.update(true, 0);
  assert.equal(g.update(true, 700).fired, true);
});

function solid(w, h, rgb) {
  const a = new Uint8ClampedArray(w * h * 4);
  for (let i = 0; i < w * h; i++) a.set([rgb[0], rgb[1], rgb[2], 255], i * 4);
  return a;
}

test("the room learns background pixels and ignores the person", () => {
  const w = 8, h = 4;
  const room = new core.RoomModel(w, h);
  const person = new Uint8Array(w * h);
  // person covers columns 3-4
  for (let y = 0; y < h; y++) { person[y * w + 3] = 255; person[y * w + 4] = 255; }
  const frame = solid(w, h, [10, 20, 30]);
  for (let y = 0; y < h; y++) frame.set([250, 0, 0, 255], (y * w + 3) * 4);
  room.update(frame, person, Infinity);
  assert.equal(room.seenFraction(), 6 / 8);
  const { rgba, guessed } = room.render();
  assert.equal(guessed, 2 / 8);
  // the person's red never leaks into the room; the hole is filled with the
  // surrounding colour
  for (let i = 0; i < w * h; i++) {
    assert.ok(Math.abs(rgba[i * 4] - 10) <= 1, `r at ${i} = ${rgba[i * 4]}`);
    assert.ok(Math.abs(rgba[i * 4 + 2] - 30) <= 1);
  }
});

test("the guess blends the colours around the hole", () => {
  const w = 16, h = 1;
  const room = new core.RoomModel(w, h);
  const frame = new Uint8ClampedArray(w * 4);
  const person = new Uint8Array(w);
  for (let x = 0; x < w; x++) {
    frame.set(x < 8 ? [0, 0, 0, 255] : [200, 200, 200, 255], x * 4);
    if (x >= 6 && x <= 9) person[x] = 255;
  }
  room.update(frame, person, Infinity);
  const { rgba } = room.render();
  assert.equal(rgba[0], 0);
  assert.equal(rgba[15 * 4], 200);
  const mid = rgba[7 * 4];
  assert.ok(mid > 20 && mid < 180, `hole is a blend, got ${mid}`);
});

test("moving around fills the room: two positions see everything", () => {
  const w = 10, h = 2;
  const room = new core.RoomModel(w, h);
  const frame = solid(w, h, [90, 90, 90]);
  const left = new Uint8Array(w * h), right = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < 4; x++) { left[y * w + x] = 255; right[y * w + x + 6] = 255; }
  room.update(frame, left, Infinity);
  room.update(frame, right, Infinity);
  assert.equal(room.render().guessed, 0);
});

test("a capped weight turns into a moving average that follows the light", () => {
  const room = new core.RoomModel(1, 1);
  for (let i = 0; i < 50; i++) room.update(solid(1, 1, [100, 100, 100]), null, 10);
  for (let i = 0; i < 30; i++) room.update(solid(1, 1, [200, 200, 200]), null, 10);
  assert.ok(room.rgb[0] > 190, `followed to ${room.rgb[0]}`);
});

test("seeding from a saved room counts as seen", () => {
  const room = new core.RoomModel(2, 2);
  room.seed(solid(2, 2, [1, 2, 3]), 3);
  assert.equal(room.seenFraction(), 1);
  assert.equal(room.render().rgba[2], 3);
});

test("an empty room renders grey and is all guessed", () => {
  const room = new core.RoomModel(3, 3);
  const { rgba, guessed } = room.render();
  assert.equal(guessed, 1);
  assert.equal(rgba[0], 128);
});

test("resampleMask keeps corners and scales", () => {
  const src = Uint8Array.from([0, 255, 255, 0]);
  const out = core.resampleMask(src, 2, 2, 4, 4);
  assert.equal(out.length, 16);
  assert.equal(out[0], 0);
  assert.equal(out[3], 255);
  assert.equal(out[12], 255);
  assert.equal(out[15], 0);
});

test("dilateMask grows the person by r", () => {
  const w = 7, h = 7;
  const src = new Uint8Array(w * h);
  src[3 * w + 3] = 200;
  const out = core.dilateMask(src, w, h, 2);
  assert.equal(out[1 * w + 1], 200);
  assert.equal(out[5 * w + 5], 200);
  assert.equal(out[0], 0);
  assert.equal(out[6 * w + 6], 0);
});

test("maxInto holds the larger of the two masks", () => {
  const dst = Uint8Array.from([10, 200]);
  core.maxInto(dst, Uint8Array.from([100, 100]), 0.5);
  assert.deepEqual(Array.from(dst), [50, 200]);
});

test("the transition vanishes, holds, and comes back", () => {
  const t = new core.Transition({ vanishMs: 1000, appearMs: 500 });
  assert.equal(t.state, "visible");
  t.toggle(0);
  assert.equal(t.state, "vanishing");
  t.tick(500);
  assert.ok(Math.abs(t.progress - 0.5) < 1e-9);
  t.tick(1200);
  assert.equal(t.state, "vanished");
  assert.equal(t.progress, 1);
  t.toggle(2000);
  assert.equal(t.state, "appearing");
  t.tick(2250);
  assert.ok(Math.abs(t.progress - 0.5) < 1e-9);
  // reverse mid-way: goes back out from where it is
  t.toggle(2250);
  assert.equal(t.state, "vanishing");
  t.tick(2750);
  assert.equal(t.progress, 1);
});
