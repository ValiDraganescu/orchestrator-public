// === Orchestrator X drafts: boot (x.com) ===
// Wires the pieces: the posted-tweet recorder, the compose-modal button,
// the reply-box strip and the article composer's button. One throttled MutationObserver plus a cheap
// pathname check (x.com navigates without page loads) drive both scans.

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const LOG = "[Orchestrator x-drafts]";

  function isXHost() {
    const h = window.location.hostname;
    return h === "x.com" || h.endsWith(".x.com") || h === "twitter.com" || h.endsWith(".twitter.com");
  }

  let pending = false;
  function schedule() {
    if (pending) return;
    pending = true;
    setTimeout(() => {
      pending = false;
      try { ns.xDraftsCompose.scan(); } catch (e) { console.warn(LOG, "compose scan:", e); }
      try { ns.xArticlesCompose.scan(); } catch (e) { console.warn(LOG, "article scan:", e); }
      ns.xDraftsReply.scan().catch((e) => console.warn(LOG, "reply scan:", e));
    }, 150);
  }

  function start() {
    if (!isXHost()) return;
    ns.xDraftsPosted.start();
    ns.xDraftsCompose.start();
    ns.xArticlesCompose.start();
    ns.xDraftsReply.start();
    new MutationObserver(schedule).observe(document.body, { childList: true, subtree: true });
    let path = window.location.pathname;
    setInterval(() => {
      if (window.location.pathname !== path) { path = window.location.pathname; schedule(); }
    }, 400);
    schedule();
    console.log(LOG, "ready");
  }

  if (typeof window !== "undefined" && browser && browser.runtime && !window.__orcSkipAutoBoot) {
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
    else start();
  }
})();
