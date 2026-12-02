// === Orchestrator X drafts: app client (content script) ===
// Talks to the app through the background relay (background-xdrafts.js →
// native host `orc` → control socket). Media arrives in base64 chunks and
// is reassembled into a File the composer's file input accepts.

(function () {
  const browser = globalThis.browser || globalThis.chrome;
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const core = ns.xDraftsCore;

  function call(event, args) {
    return new Promise((resolve, reject) => {
      try {
        browser.runtime.sendMessage({ kind: "xdrafts", event, args: args || {} }, (response) => {
          const lastErr = browser.runtime.lastError;
          if (lastErr) return reject(new Error(lastErr.message));
          if (!response) return reject(new Error("no response from the extension"));
          if (!response.ok) return reject(new Error(response.error || "request failed"));
          resolve(response.result);
        });
      } catch (e) {
        reject(e);
      }
    });
  }

  // Short cache so the composer button, picker and reply strip share one
  // list fetch.
  let listCache = null;
  let listAt = 0;
  const LIST_TTL_MS = 5000;

  async function listDrafts(force) {
    if (!force && listCache && Date.now() - listAt < LIST_TTL_MS) return listCache;
    const r = await call("x_list_drafts", { include_posts: true });
    listCache = (r && r.drafts) || [];
    listAt = Date.now();
    return listCache;
  }

  function invalidate() {
    listCache = null;
  }

  /** `includeContent` adds an article's editor content and markdown. */
  async function getDraft(id, includeContent) {
    const r = await call("x_get_draft", includeContent ? { id, include_content: true } : { id });
    return r && r.draft;
  }

  /** Article state: "draft" | "loaded" | "published", with the x.com URL. */
  async function markArticle(id, state, url) {
    invalidate();
    const r = await call("x_article_mark", url ? { id, state, url } : { id, state });
    return r && r.draft;
  }

  async function findByTweet(tweetId) {
    return call("x_draft_find_by_tweet", { tweet_id: tweetId });
  }

  async function markPosted(id, index, tweetId, url) {
    invalidate();
    const r = await call("x_draft_mark_posted", { id, index, tweet_id: tweetId, url });
    return r && r.draft;
  }

  /** Download one library file. `onProgress(fraction)`. */
  async function fetchMediaFile(draftId, media, onProgress) {
    const asm = core.createChunkAssembler();
    for (;;) {
      const chunk = await call("x_draft_media_chunk", { id: draftId, media_id: media.id, offset: asm.nextOffset });
      const st = asm.add(chunk);
      if (onProgress) onProgress(asm.progress);
      if (st.done) break;
      if (!chunk.length) throw new Error(`empty chunk at ${chunk.offset}`);
    }
    return new File([asm.blob()], media.name || asm.name, { type: media.mime || asm.mime });
  }

  ns.xDraftsClient = { call, listDrafts, invalidate, getDraft, markArticle, findByTweet, markPosted, fetchMediaFile };
})();
