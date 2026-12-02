// Vanish Cam's fish school (src/vanish/vanish-fish.js): fish come in from
// an edge, swim across, leave on the other side, and both layers show up.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const { School } = require("../src/vanish/vanish-fish.js");

function seeded(seed) {
  let s = seed >>> 0;
  return () => ((s = (s * 1664525 + 1013904223) >>> 0) / 4294967296);
}

test("a fish enters off screen and swims toward the other side", () => {
  const school = new School({ rand: seeded(1) });
  school.step(0.016, 16 / 9);
  assert.equal(school.fish.length, 1);
  const f = school.fish[0];
  assert.ok(f.dir > 0 ? f.x < 0.05 : f.x > 0.95, "starts at an edge");
  const x0 = f.x;
  school.step(1, 16 / 9);
  assert.ok((f.x - x0) * f.dir > 0, "moves in its direction");
});

test("fish leave once fully past the far edge, and the school refills", () => {
  const school = new School({ rand: seeded(2), target: 3 });
  const seen = new Set();
  let maxOnScreen = 0;
  for (let i = 0; i < 60 * 60; i++) {
    school.step(1 / 60, 16 / 9);
    maxOnScreen = Math.max(maxOnScreen, school.fish.length);
    for (const f of school.fish) {
      seen.add(f);
      const half = f.len / 2 / (16 / 9);
      assert.ok(f.x > -half - 0.01 && f.x < 1 + half + 0.01, "never far off screen");
    }
  }
  assert.ok(maxOnScreen <= 3);
  assert.ok(seen.size > 8, `a minute brings many fish (${seen.size})`);
});

test("some swim behind you and some in front, front ones bigger", () => {
  const school = new School({ rand: seeded(3) });
  const fish = Array.from({ length: 200 }, () => school.spawn(16 / 9));
  const behind = fish.filter((f) => f.behind), front = fish.filter((f) => !f.behind);
  assert.ok(behind.length > 50 && front.length > 50);
  assert.ok(Math.max(...behind.map((f) => f.len)) <= Math.min(...front.map((f) => f.len)));
  assert.ok(fish.some((f) => f.dir > 0) && fish.some((f) => f.dir < 0), "both directions");
  assert.deepEqual([...new Set(fish.map((f) => f.species))].sort(), [0, 1, 2, 3]);
});

test("clear empties the tank", () => {
  const school = new School({ rand: seeded(4) });
  school.step(0.1, 1);
  school.clear();
  assert.equal(school.fish.length, 0);
});
