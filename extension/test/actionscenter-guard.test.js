// The Actions Center dashboards fix (src/actionscenter/di-cycle-guard.js).
// `Injector` below copies the part of Angular's R3Injector the guard relies
// on: records in a Map, created with NOT_YET, flipped to CIRCULAR while the
// factory runs, and a throw (NG0200) when a CIRCULAR record is read.

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const { install } = require("../src/actionscenter/di-cycle-guard.js");

function world() {
  class PageMap extends Map {}
  const lines = [];
  const state = install(PageMap, (line) => lines.push(line));

  const NOT_YET = {};
  const CIRCULAR = {};
  class Injector {
    constructor() { this.records = new PageMap(); }
    provide(token, factory) {
      this.records.set(token, { factory, value: NOT_YET, jc: undefined });
    }
    provideValue(token, value) {
      this.records.set(token, { factory: undefined, value, jc: undefined });
    }
    get(token, optional) {
      const record = this.records.get(token);
      if (record === undefined) {
        if (optional) return null;
        throw new Error("NG0201");
      }
      if (record.value === CIRCULAR) throw new Error("NG0200");
      if (record.value === NOT_YET) {
        record.value = CIRCULAR;
        record.value = record.factory(this);
      }
      return record.value;
    }
  }
  return { PageMap, Injector, state, lines };
}

/// Two ordinary services, so the guard has seen CIRCULAR on two records.
function warmUp(injector) {
  injector.provide("clock", () => ({ now: 1 }));
  injector.provide("logger", (i) => ({ clock: i.get("clock") }));
  injector.get("logger");
}

test("a service stuck mid-construction is answered as not available", () => {
  const { Injector, state, lines } = world();
  const injector = new Injector();
  warmUp(injector);

  let calls = 0;
  injector.provide("survey", () => { calls += 1; throw new Error("boom"); });
  assert.throws(() => injector.get("survey"), /boom/);

  // Angular leaves the record CIRCULAR: without the guard this is NG0200.
  assert.equal(injector.get("survey", true), null);
  assert.equal(injector.get("survey", true), null);
  assert.equal(calls, 1);
  assert.deepEqual(state.broken, ["survey"]);
  assert.equal(lines.length, 1, "logged once per service");
});

test("a real cycle resolves, the inner side gets null", () => {
  const { Injector } = world();
  const injector = new Injector();
  warmUp(injector);

  injector.provide("a", (i) => ({ name: "a", b: i.get("b") }));
  injector.provide("b", (i) => ({ name: "b", a: i.get("a", true) }));

  const a = injector.get("a");
  assert.equal(a.b.name, "b");
  assert.equal(a.b.a, null);
  assert.equal(injector.get("a"), a, "the finished service is the real one afterwards");
});

test("healthy services, plain values and other maps are left alone", () => {
  const { PageMap, Injector, state } = world();
  const injector = new Injector();
  warmUp(injector);

  const empty = {};
  injector.provide("emptyFromFactory", () => empty);
  injector.provideValue("emptyValue", {});
  assert.equal(injector.get("emptyFromFactory"), empty);
  assert.equal(injector.get("emptyFromFactory"), empty);
  assert.deepEqual(injector.get("emptyValue"), {});
  assert.equal(injector.get("clock").now, 1);
  assert.equal(injector.get("missing", true), null);

  const other = new PageMap([["k", { factory: () => 1, value: {}, jc: 0 }], ["n", 7]]);
  assert.deepEqual(other.get("k").value, {});
  assert.equal(other.get("n"), 7);
  assert.equal(other.get("nope"), undefined);
  assert.deepEqual(state.broken, []);
});

test("nothing is changed before the injector's sentinels are known", () => {
  const { Injector, state } = world();
  const injector = new Injector();
  // First service ever, and it cycles on itself: CIRCULAR was never seen on
  // two records, so the guard stays out and Angular's own error stands.
  injector.provide("selfish", (i) => i.get("selfish"));
  assert.throws(() => injector.get("selfish"), /NG0200/);
  assert.deepEqual(state.broken, []);
});
