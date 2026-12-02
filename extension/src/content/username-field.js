// === Orchestrator Password Manager: which input is the username? ===
//
// Given the password field, find the username input that belongs to it.
// The answer is the nearest one, not the first match anywhere in the
// <form>: ASP.NET sites (namecheap.com) wrap the WHOLE page in one form,
// so a form-wide search found the footer's newsletter email box before
// the login's username box and filled the username there.
//
// Walk up from the password field to the smallest ancestor that holds a
// text-like input before it; among those, the best-named one wins
// (autocomplete=username, then user/login/email names), and on a tie the
// one closest to the password. Only when nothing precedes the password
// anywhere do inputs after it count (same walk, closest first).
//
// Shared by passwords.js (content script, via window) and node tests
// (module.exports). `isVisible` is injected: jsdom has no layout.

(function () {
  const TEXT_LIKE = 'input:not([type]), input[type="text"], input[type="email"], input[type="tel"]';

  // Most specific first. A candidate's score is the index of the first
  // rule it matches (lower is better); unmatched plain inputs score last.
  const RULES = [
    'input#resolving_input',
    'input[autocomplete="username"]',
    'input[autocomplete="email"]',
    'input[name*="user" i]',
    'input[id*="user" i]',
    'input[aria-label*="user" i]',
    'input[placeholder*="user" i]',
    'input[name*="login" i]',
    'input[id*="login" i]',
    'input[aria-label*="login" i]',
    'input[type="email"]',
    'input[name*="email" i]',
    'input[id*="email" i]',
    'input[aria-label*="email" i]',
    'input[placeholder*="email" i]',
  ];

  function score(el) {
    for (let i = 0; i < RULES.length; i++) {
      if (el.matches(RULES[i])) return i;
    }
    return RULES.length;
  }

  // Best score; ties go to the candidate nearest the password field.
  // `ordered` runs nearest-first.
  function pick(ordered) {
    let best = null;
    let bestScore = Infinity;
    for (const el of ordered) {
      const s = score(el);
      if (s < bestScore) {
        best = el;
        bestScore = s;
      }
    }
    return best;
  }

  function findUsernameField(passwordField, { isVisible = () => true } = {}) {
    if (!passwordField) return null;
    const NodeRef = passwordField.ownerDocument.defaultView.Node;
    const usable = (el) =>
      el !== passwordField && !el.disabled && el.type !== "hidden" && isVisible(el);
    const isBefore = (el) =>
      (passwordField.compareDocumentPosition(el) & NodeRef.DOCUMENT_POSITION_PRECEDING) !== 0;

    for (const wantBefore of [true, false]) {
      for (let scope = passwordField.parentElement; scope; scope = scope.parentElement) {
        const found = Array.from(scope.querySelectorAll(TEXT_LIKE))
          .filter((el) => usable(el) && isBefore(el) === wantBefore);
        if (found.length) {
          // Document order; nearest-first means reversed for inputs before.
          return pick(wantBefore ? found.reverse() : found);
        }
      }
    }
    return null;
  }

  const api = { findUsernameField };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  if (typeof window !== "undefined") window.OrchestratorUsernameField = api;
})();
