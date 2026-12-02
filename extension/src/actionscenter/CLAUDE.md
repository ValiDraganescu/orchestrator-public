# Actions Center dashboards fix

`di-cycle-guard.js` makes Google Actions Center's Dashboards pages render
again (`actionscenter.google.com/dashboards/…`). It is a workaround for a
bug on Google's side, found 2026-11-10. Google's banner on the page says a
fix is rolling out; once it has, this script does nothing and can be
deleted (the manifest entry in both manifests, this folder, the test).

## The bug

Each chart widget's constructor injects an optional root service. That
service's record in Angular's root injector is stuck in the "being
constructed" state, so every lookup throws `NG0200` (circular dependency),
logged as `ERROR nf` from the minified bundle. No widget is built and the
dashboard canvas stays 2px tall.

## The fix

Angular's `R3Injector` keeps providers in a native `Map` of records,
`{ factory, value, multi }` (Google's build renames `multi`; `factory` and
`value` keep their names). `value` is the `NOT_YET` sentinel until first
use and the `CIRCULAR` sentinel while the factory runs. Reading a
`CIRCULAR` record always throws.

The script runs in the page's MAIN world at `document_start` and wraps
`Map.prototype.get`: a read that returns a `CIRCULAR` record gets a record
holding `null` instead. The optional injection returns `null` and the
widget builds without that service.

- It learns both sentinels from the injector's behaviour, never from
  minified names: `NOT_YET` from the first record passed to `Map.set`,
  `CIRCULAR` by looking at a `NOT_YET` record right after it was read (the
  same object must show up on two records). Until both are known it
  changes nothing.
- It only changes a lookup that was about to throw. Each affected service
  is logged once (`[Orchestrator] Actions Center: …`), and
  `window.__orcActionsCenterGuard.broken` lists them.
- A non-optional dependency answered with `null` can still fail later in
  the code that uses it. That is no worse than the throw it replaces.

Tests: `test/actionscenter-guard.test.js` (a small copy of the injector's
record handling: stuck service, real cycle, healthy services untouched).
