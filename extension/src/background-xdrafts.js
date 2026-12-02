// === Orchestrator X drafts: background relay ===
// Content scripts and the popup send `{ kind: "xdrafts", event, args }`
// (the YouTube buttons the same with kind "youtube");
// this relays the event to the native host (`orc`) and answers
// `{ ok, result }` / `{ ok: false, error }`.
//
// Media bytes: `x_draft_media_chunk` replies are ≤640 KiB raw (~870 KB as
// base64), under Chrome's 1 MB native-messaging cap. They go over ONE
// long-lived `connectNative` port instead of `sendNativeMessage`, which
// would start a new `orc` process per chunk — a 200 MB video is ~400
// chunks. The host answers in order, so replies resolve a FIFO queue.

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const NATIVE_HOST = "com.orchestrator.assistant";
  const LOG = "[Orchestrator bg x-drafts]";
  const EVENTS = new Set([
    "x_list_drafts",
    "x_get_draft",
    "x_draft_mark_posted",
    "x_draft_find_by_tweet",
    "x_article_mark",
    // The YouTube download buttons (content/youtube.js, kind "youtube").
    "youtube_download",
    "youtube_download_status",
    "youtube_library",
  ]);
  const PORT_IDLE_MS = 30000;

  let port = null;
  let queue = [];
  let idleTimer = null;

  function failAll(message) {
    const waiting = queue;
    queue = [];
    for (const w of waiting) w.reject(new Error(message));
  }

  function openPort() {
    if (port) return port;
    port = browser.runtime.connectNative(NATIVE_HOST);
    port.onMessage.addListener((msg) => {
      const w = queue.shift();
      if (!w) return;
      if (msg && msg.error) w.reject(new Error(msg.error));
      else w.resolve(msg ? msg.result : null);
      armIdle();
    });
    port.onDisconnect.addListener(() => {
      const err = browser.runtime.lastError;
      port = null;
      failAll((err && err.message) || "native host disconnected");
    });
    return port;
  }

  function armIdle() {
    if (idleTimer) clearTimeout(idleTimer);
    idleTimer = setTimeout(() => {
      idleTimer = null;
      if (port && queue.length === 0) {
        try { port.disconnect(); } catch (_e) { /* already gone */ }
        port = null;
      }
    }, PORT_IDLE_MS);
  }

  function viaPort(message) {
    return new Promise((resolve, reject) => {
      try {
        const p = openPort();
        queue.push({ resolve, reject });
        p.postMessage(message);
      } catch (e) {
        reject(e);
      }
    });
  }

  async function viaOneShot(message) {
    const response = await browser.runtime.sendNativeMessage(NATIVE_HOST, message);
    if (response && response.error) throw new Error(response.error);
    return response ? response.result : null;
  }

  function relay(event, args) {
    const message = Object.assign({}, args || {}, { event });
    if (event === "x_draft_media_chunk") return viaPort(message);
    if (!EVENTS.has(event)) return Promise.reject(new Error(`unknown x-drafts event ${event}`));
    return viaOneShot(message);
  }

  browser.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (!msg || (msg.kind !== "xdrafts" && msg.kind !== "youtube")) return false;
    relay(msg.event, msg.args)
      .then((result) => sendResponse({ ok: true, result }))
      .catch((error) => {
        console.warn(LOG, msg.event, "failed:", error && error.message);
        sendResponse({ ok: false, error: (error && error.message) || "native messaging error" });
      });
    return true;
  });

  console.log(LOG, "loaded");
})();
