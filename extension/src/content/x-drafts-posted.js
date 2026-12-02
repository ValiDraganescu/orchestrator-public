// === Orchestrator X drafts: record what got posted ===
// How a posted tweet finds its way back to the draft:
//
// When we fill a composer we "arm" this tab with what we put there
// (draft id + the posts' texts, and for a reply the tweet it replies to).
// x-post-observer.js (page world) sees x.com's own CreateTweet GraphQL
// response — the server's answer carries the new post's id — and forwards
// it here. matchCreated() pairs it with the armed post by text (tolerant of
// small edits) or by reply chain, and we record it with
// `x_draft_mark_posted`. Network observation beats scraping the timeline:
// the id comes from x.com itself, the moment it exists, on any page, and a
// whole thread posted from the "+" composer yields one CreateTweet per
// post in order.
//
// The armed state lives in this tab's sessionStorage, so it survives
// x.com's in-app navigation and stays out of other tabs.

(function () {
  const ns = (window.Orchestrator = window.Orchestrator || {});
  const core = ns.xDraftsCore;
  const LOG = "[Orchestrator x-drafts]";
  const KEY = "orc-xdrafts-armed";
  const TAG = "orc-x-create-tweet";

  function load() {
    try { return JSON.parse(sessionStorage.getItem(KEY) || "null"); } catch (_e) { return null; }
  }

  function save(armed) {
    try {
      if (armed) sessionStorage.setItem(KEY, JSON.stringify(armed));
      else sessionStorage.removeItem(KEY);
    } catch (_e) { /* storage blocked */ }
  }

  function arm(plan, extra) {
    save(core.armFill(plan, extra));
  }

  function disarm() {
    save(null);
  }

  function announce(detail) {
    document.dispatchEvent(new CustomEvent("orc-xdrafts-changed", { detail }));
  }

  // One CreateTweet at a time: a thread posts several in quick succession.
  let chain = Promise.resolve();

  async function handleCreated(created) {
    const armed = load();
    if (!armed) return;
    const { match, armed: next } = core.matchCreated(armed, created);
    save(next);
    if (!match) {
      console.log(LOG, "new post", created.tweetId, "is not from the armed draft");
      return;
    }
    const url = core.tweetUrl(created.screenName, created.tweetId);
    try {
      const draft = await ns.xDraftsClient.markPosted(armed.draftId, match.index, created.tweetId, url);
      announce({ draft, index: match.index, tweetId: created.tweetId, url });
      const p = core.threadProgress(draft);
      if (p.done) {
        ns.xDraftsUI.toast(draft.post_count > 1 ? `“${draft.title}” is fully posted (${p.label}).` : `Posted “${draft.title}”.`);
      } else if (!next) {
        // Nothing else armed: the rest continue as replies.
        ns.xDraftsUI.toast(`Post ${match.index + 1} of “${draft.title}” recorded · ${p.label}`, {
          actionLabel: `Reply with post ${p.nextNumber}`,
          actionHref: url,
        });
      }
    } catch (e) {
      console.warn(LOG, "recording the post failed:", e && e.message);
      ns.xDraftsUI.toast(`Posted, but Orchestrator could not record it: ${e && e.message}`, { isError: true });
    }
  }

  function onMessage(event) {
    if (event.source !== window || !event.data || event.data.source !== TAG) return;
    const created = core.parseCreateTweet(event.data.body, event.data.response);
    if (!created) return;
    chain = chain.then(() => handleCreated(created)).catch(() => {});
  }

  function start() {
    window.addEventListener("message", onMessage);
  }

  ns.xDraftsPosted = { arm, disarm, load, start };
})();
