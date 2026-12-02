// === Orchestrator Vanish Cam: bridge (isolated world, meet.google.com) ===
// The page-world script (vanish-cam.js) has no chrome.runtime, so it can't
// know the extension's URL. This tells it where the engine iframe lives:
// once at document_start, again whenever the page asks ("hello"), and as
// a data attribute on <html> as a fallback.

(function () {
  "use strict";
  let engine;
  try {
    engine = chrome.runtime.getURL("src/vanish/engine.html");
  } catch (_e) {
    return;
  }
  const announce = () => window.postMessage({ source: "orc-vanish-bridge", engine }, location.origin);
  const stamp = () => {
    if (!document.documentElement) return false;
    document.documentElement.dataset.orcVanishEngine = engine;
    return true;
  };
  if (!stamp()) {
    const mo = new MutationObserver(() => { if (stamp()) mo.disconnect(); });
    mo.observe(document, { childList: true });
  }
  window.addEventListener("message", (event) => {
    const d = event.data;
    if (event.source === window && d && d.source === "orc-vanish-page" && d.type === "hello") announce();
  });
  announce();
})();
