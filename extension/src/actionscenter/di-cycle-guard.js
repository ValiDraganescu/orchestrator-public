// === Orchestrator: Actions Center dashboards fix (page world) ===
// Runs in actionscenter.google.com's MAIN world at document_start
// (manifest "world": "MAIN"), before Google's Angular bundle.
//
// Why: the Dashboards pages render blank. Every chart widget asks Angular's
// injector for an optional service whose injector record is stuck "being
// constructed", so the lookup throws NG0200 (circular dependency) and the
// widget is never built. See CLAUDE.md beside this file.
//
// What: Angular keeps its providers in a Map of records
// ({ factory, value, multi }, the last one renamed by the minifier). A record's value is one of two sentinel
// objects until the service exists: NOT_YET, then CIRCULAR while its
// factory runs. Reading a record that is CIRCULAR always throws. This
// script wraps Map.prototype.get and answers such a read with "no such
// service" (a record holding null) instead, so an optional dependency
// comes back null and the widget builds without it.
//
// It only ever changes a lookup that was about to throw. The sentinels are
// learned from what the injector does, never from minified names, so a new
// bundle from Google needs no change here.

(function () {
  "use strict";

  function isEmptyPlainObject(v) {
    return v !== null && typeof v === "object" &&
      Object.getPrototypeOf(v) === Object.prototype &&
      Object.keys(v).length === 0;
  }

  // An injector record that still has (or had) a factory to run. Google's
  // build keeps the names `factory` and `value` but renames `multi` (to
  // `jc` in 2026-11), so the third field is matched by count, not by name.
  function isRecord(r) {
    return r !== null && typeof r === "object" &&
      typeof r.factory === "function" && "value" in r &&
      Object.getPrototypeOf(r) === Object.prototype &&
      Object.keys(r).length === 3;
  }

  function tokenName(token) {
    try {
      if (typeof token === "function") return token.name || "(anonymous class)";
      return String(token);
    } catch (_e) {
      return "(unnamed)";
    }
  }

  /// Wraps `MapCtor.prototype.get` / `.set`. Returns what it did, for tests:
  /// `broken` lists the tokens whose lookup was answered with null.
  function install(MapCtor, log) {
    const proto = MapCtor.prototype;
    const origGet = proto.get;
    const origSet = proto.set;
    const UNKNOWN = {};
    const state = { notYet: UNKNOWN, circular: UNKNOWN, broken: [] };

    // CIRCULAR is learned by watching a NOT_YET record right after it was
    // read: the injector flips it to CIRCULAR before running the factory.
    // A factory that returned its own `{}` would look the same once, so the
    // same object has to show up on two different records.
    let pending = null;
    let candidate = UNKNOWN;
    let candidateRecord = null;

    function settle() {
      const record = pending;
      pending = null;
      if (state.circular !== UNKNOWN) return;
      const v = record.value;
      if (v === state.notYet || !isEmptyPlainObject(v)) return;
      if (candidate === v && candidateRecord !== record) {
        state.circular = v;
      } else if (candidate !== v) {
        candidate = v;
        candidateRecord = record;
      }
    }

    // NOT_YET is the value every record is created with.
    const wrappedSet = function (key, value) {
      if (state.notYet === UNKNOWN && isRecord(value) && isEmptyPlainObject(value.value)) {
        state.notYet = value.value;
        if (proto.set === wrappedSet) proto.set = origSet;
      }
      return origSet.call(this, key, value);
    };
    proto.set = wrappedSet;

    proto.get = function (key) {
      const r = origGet.call(this, key);
      if (pending !== null) settle();
      if (r === null || typeof r !== "object" || !isRecord(r)) return r;
      const v = r.value;
      if (v === state.notYet) {
        pending = r;
        return r;
      }
      if (v === state.circular) {
        const name = tokenName(key);
        if (state.broken.indexOf(name) === -1) {
          state.broken.push(name);
          if (log) {
            log("[Orchestrator] Actions Center: \"" + name + "\" is stuck in a dependency cycle; " +
              "answering it as not available so the page can render.");
          }
        }
        return { factory: undefined, value: null };
      }
      return r;
    };

    return state;
  }

  if (typeof module !== "undefined" && module.exports) {
    module.exports = { install };
    return;
  }
  if (window.__orcActionsCenterGuard) return;
  window.__orcActionsCenterGuard = install(Map, function (line) { console.info(line); });
})();
