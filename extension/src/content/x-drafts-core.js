// === Orchestrator X drafts: pure logic ===
// No DOM, no extension APIs: the fill plan, thread progress, labels, media
// chunk reassembly and the posted-tweet matcher. Loaded as a content
// script on x.com, by the popup, and by node tests (module.exports).
// Draft objects are the app's wire shape (XDraftCommands.draftDict).

(function () {
  // -- Labels ------------------------------------------------------------

  function plural(n, one, many) {
    return `${n} ${n === 1 ? one : many || one + "s"}`;
  }

  /** "2 images · 1 video", or "text only". */
  function mediaLabel(draft) {
    const s = (draft && draft.media_summary) || {};
    const parts = [];
    if (s.images) parts.push(plural(s.images, "image"));
    if (s.gifs) parts.push(plural(s.gifs, "GIF"));
    if (s.videos) parts.push(plural(s.videos, "video"));
    return parts.length ? parts.join(" · ") : "text only";
  }

  /** Short thumbnail label: "3 media", "1 img", "1 video", "text", "article". */
  function thumbLabel(draft) {
    if (draft && draft.kind === "article") return "article";
    const s = (draft && draft.media_summary) || {};
    const total = (s.images || 0) + (s.gifs || 0) + (s.videos || 0);
    if (!total) return "text";
    if (total === 1) return s.videos ? "video" : s.gifs ? "gif" : "1 img";
    return `${total} media`;
  }

  /** "Thread · 4", "Post" or "Article". */
  function kindLabel(draft) {
    if (draft.kind === "article") return "Article";
    return draft.kind === "thread" ? `Thread · ${draft.post_count}` : "Post";
  }

  /** "25m ago", "2h ago", "yesterday", "3d ago", "just now". */
  function ageLabel(iso, now) {
    const t = Date.parse(iso);
    if (!Number.isFinite(t)) return "";
    const mins = Math.max(0, Math.floor(((now || Date.now()) - t) / 60000));
    if (mins < 1) return "just now";
    if (mins < 60) return `${mins}m ago`;
    const hours = Math.floor(mins / 60);
    if (hours < 24) return `${hours}h ago`;
    const days = Math.floor(hours / 24);
    if (days === 1) return "yesterday";
    return `${days}d ago`;
  }

  /** "agent launch-writer" or "you". */
  function sourceLabel(draft) {
    const by = (draft && draft.created_by) || {};
    if (by.agent) return `agent ${by.agent}`;
    if (by.address && by.address !== "agent") return `agent ${String(by.address).split(":")[0]}`;
    return "you";
  }

  function sourceLine(draft, now) {
    const age = ageLabel(draft.created_at, now);
    return age ? `${sourceLabel(draft)} · ${age}` : sourceLabel(draft);
  }

  // -- List filtering + grouping -----------------------------------------

  function searchDrafts(drafts, query) {
    const q = String(query || "").trim().toLowerCase();
    if (!q) return drafts.slice();
    const words = q.split(/\s+/);
    return drafts.filter((d) => {
      const hay = [d.title, d.preview, sourceLabel(d), d.kind].join(" ").toLowerCase();
      return words.every((w) => hay.includes(w));
    });
  }

  /**
   * Popup groups, newest first: In progress (a thread being posted, an
   * article loaded in x.com's editor) / Drafts / Posted (incl. published
   * articles).
   */
  function groupDrafts(drafts) {
    const by = (...s) => drafts.filter((d) => s.includes(d.status));
    return { inProgress: by("posting", "loaded"), drafts: by("draft"), posted: by("posted", "published") };
  }

  // -- Thread progress ---------------------------------------------------

  /**
   * Where a draft stands. `dots` is one entry per post:
   * "posted" | "next" | "todo". `chips` lists the posts still to go.
   */
  function threadProgress(draft) {
    const total = draft.post_count || (draft.posts ? draft.posts.length : 0);
    const posted = new Set((draft.posted || []).map((p) => p.index));
    let nextIndex = null;
    for (let i = 0; i < total; i++) {
      if (!posted.has(i)) { nextIndex = i; break; }
    }
    const lastPosted = (draft.posted || []).reduce((a, p) => (!a || p.index > a.index ? p : a), null);
    const dots = [];
    for (let i = 0; i < total; i++) {
      dots.push(posted.has(i) ? "posted" : i === nextIndex ? "next" : "todo");
    }
    const chips = [];
    for (let i = 0; i < total; i++) {
      if (!posted.has(i)) chips.push({ index: i, number: i + 1, next: i === nextIndex });
    }
    return {
      total,
      postedCount: posted.size,
      nextIndex,
      nextNumber: nextIndex === null ? null : nextIndex + 1,
      done: nextIndex === null,
      label: `${posted.size} of ${total} posted`,
      lastPosted,
      dots,
      chips,
    };
  }

  /**
   * What the reply box on the page of tweet `tweetId` should offer, given
   * the draft that recorded it at `index`:
   *  - "fill":     the page is the last posted post; offer the next one.
   *  - "continue": an earlier post; the chain continues from a later one.
   *  - "done":     every post is out.
   */
  function replyContext(draft, index) {
    const p = threadProgress(draft);
    if (p.done) return { mode: "done", progress: p };
    if (p.lastPosted && p.lastPosted.index !== index) {
      return { mode: "continue", progress: p, continueUrl: p.lastPosted.url };
    }
    return { mode: "fill", progress: p };
  }

  // -- Fill plan ---------------------------------------------------------

  /**
   * Which posts to put where.
   *   mode "thread": every remaining post into X's thread composer.
   *   mode "first":  only the first remaining post; the rest are replies.
   *   mode "reply":  the single post `index` into a reply box.
   */
  function buildFillPlan(draft, opts) {
    const o = opts || {};
    const posts = draft.posts || [];
    const posted = new Set((draft.posted || []).map((p) => p.index));
    const remaining = posts.filter((p) => !posted.has(p.index));
    let chosen;
    if (o.mode === "reply") {
      const want = posts.find((p) => p.index === o.index);
      chosen = want ? [want] : [];
    } else if (draft.kind !== "thread" || o.mode === "first") {
      chosen = remaining.slice(0, 1);
    } else {
      chosen = remaining;
    }
    const steps = chosen.map((p, i) => ({
      index: p.index,
      number: p.index + 1,
      slot: i, // tweetTextarea_<slot> in a thread composer
      text: p.text || "",
      media: (p.media || []).map((m) => ({ id: m.id, name: m.name, mime: m.mime, type: m.type, bytes: m.bytes })),
    }));
    const mediaCount = steps.reduce((n, s) => n + s.media.length, 0);
    const restAfter = remaining.length - steps.length;
    let summary;
    if (o.mode === "reply") {
      summary = `post ${steps[0] ? steps[0].number : "?"} of ${posts.length}`;
    } else if (draft.kind === "thread" && o.mode === "first" && posts.length > 1) {
      summary = `post ${steps[0] ? steps[0].number : 1} of ${posts.length}, the rest wait for your replies`;
    } else {
      summary = plural(steps.length, "post");
    }
    if (mediaCount) summary += ` · ${mediaCount} media`;
    return { draftId: draft.id, title: draft.title, steps, restAfter, summary };
  }

  // -- Composer readiness ------------------------------------------------

  /**
   * Why x.com's "Post all" may be off after a fill, from what the composer
   * shows (`snapshot`: `{posts: [{text, media, uploading}], postEnabled}`,
   * read by xDraftsEditor.readComposer) against the fill `plan`. x.com
   * keeps the button disabled while any post is empty or uploading, so
   * those are the issues that block; the rest say where the composer
   * drifted from the draft. `{ready, issues: [{post, text, blocking}]}`.
   */
  function composerIssues(snapshot, plan) {
    const posts = (snapshot && snapshot.posts) || [];
    const steps = (plan && plan.steps) || [];
    const issues = [];
    const add = (post, text, blocking) => issues.push({ post, text, blocking: !!blocking });
    posts.forEach((p, i) => {
      const n = i + 1;
      const step = steps[i];
      const hasText = !!String(p.text || "").trim();
      if (!hasText && !p.media) {
        add(n, `Post ${n} is empty. x.com won't post a thread with an empty post: write it or remove it with its ×.`, true);
        return;
      }
      if (p.uploading) add(n, `Post ${n}: x.com is still uploading its media.`, true);
      if (!step) return;
      if (step.text && similarity(step.text, p.text) < MATCH_THRESHOLD) {
        add(n, `Post ${n} doesn't hold the draft's post ${step.number}.`);
      }
      if (p.media !== step.media.length) {
        add(n, `Post ${n} has ${plural(p.media, "media item", "media items")}; the draft's post ${step.number} has ${step.media.length}.`);
      }
    });
    if (posts.length < steps.length) {
      add(null, `The composer has ${plural(posts.length, "post")}; the draft has ${steps.length}.`);
    }
    if (!snapshot.postEnabled && !issues.some((i) => i.blocking)) {
      add(null, "x.com's Post button is disabled. Look for red over-limit text in a post.", true);
    }
    return { ready: !!snapshot.postEnabled && !issues.length, issues };
  }

  // -- Media chunk reassembly --------------------------------------------

  function base64ToBytes(b64) {
    const bin = atob(b64 || "");
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  /**
   * Collects `x_draft_media_chunk` replies in order. Throws on a gap,
   * overlap or a total that changes mid-stream.
   */
  function createChunkAssembler() {
    const parts = [];
    let received = 0;
    let total = null;
    let mime = "application/octet-stream";
    let name = "media";
    return {
      add(chunk) {
        if (!chunk || typeof chunk.offset !== "number") throw new Error("bad chunk");
        if (total === null) total = chunk.total;
        else if (chunk.total !== total) throw new Error("file size changed mid-download");
        if (chunk.offset !== received) throw new Error(`expected offset ${received}, got ${chunk.offset}`);
        const bytes = base64ToBytes(chunk.data_b64);
        if (typeof chunk.length === "number" && bytes.length !== chunk.length) {
          throw new Error(`chunk at ${chunk.offset} decoded to ${bytes.length} bytes, expected ${chunk.length}`);
        }
        if (chunk.mime) mime = chunk.mime;
        if (chunk.name) name = chunk.name;
        parts.push(bytes);
        received += bytes.length;
        if (received > total) throw new Error("received more bytes than the file holds");
        return { received, total, done: received >= total };
      },
      get nextOffset() { return received; },
      get done() { return total !== null && received >= total; },
      get progress() { return total ? received / total : 0; },
      bytes() {
        const out = new Uint8Array(received);
        let at = 0;
        for (const p of parts) { out.set(p, at); at += p.length; }
        return out;
      },
      blob() { return new Blob(parts, { type: mime }); },
      get mime() { return mime; },
      get name() { return name; },
    };
  }

  // -- Posted-tweet matching ---------------------------------------------

  function normalizeText(s) {
    return String(s || "")
      .replace(/https?:\/\/\S+/g, " ")
      .replace(/\s+/g, " ")
      .trim()
      .toLowerCase();
  }

  /** Dice coefficient over word sets; 1 for two empty strings. */
  function similarity(a, b) {
    const ta = new Set(normalizeText(a).split(" ").filter(Boolean));
    const tb = new Set(normalizeText(b).split(" ").filter(Boolean));
    if (!ta.size && !tb.size) return 1;
    if (!ta.size || !tb.size) return 0;
    let both = 0;
    for (const w of ta) if (tb.has(w)) both++;
    return (2 * both) / (ta.size + tb.size);
  }

  const MATCH_THRESHOLD = 0.6;
  const ARMED_TTL_MS = 2 * 60 * 60 * 1000;

  /**
   * An "armed fill" remembers what we put in a composer so the post that
   * X creates from it can be recorded: `{draftId, expected: [{index,
   * text}], inReplyTo?, chainTail?, armedAt}`.
   */
  function armFill(plan, extra) {
    return Object.assign({
      draftId: plan.draftId,
      expected: plan.steps.map((s) => ({ index: s.index, text: s.text })),
      inReplyTo: null,
      chainTail: null,
      armedAt: Date.now(),
    }, extra || {});
  }

  /**
   * Match one observed CreateTweet against an armed fill.
   * `created` = {tweetId, text, inReplyTo}. Returns {match: {index,
   * tweetId}, armed: <updated or null when exhausted>} or {match: null}.
   *
   * A post matches the first pending expected post whose text is close
   * enough (the user may tweak wording). A post that doesn't read alike
   * still matches the next expected one when it replies to the armed
   * reply target or to the previous post we matched — X's thread composer
   * posts the chain in order, each a reply to the one before.
   */
  function matchCreated(armed, created, now) {
    if (!armed || !created || !created.tweetId) return { match: null, armed };
    if ((now || Date.now()) - armed.armedAt > ARMED_TTL_MS) return { match: null, armed: null };
    const pending = armed.expected;
    if (!pending.length) return { match: null, armed: null };

    let pick = -1;
    const replyOk = !armed.inReplyTo && !armed.chainTail
      ? !created.inReplyTo
      : created.inReplyTo && (created.inReplyTo === armed.chainTail || created.inReplyTo === armed.inReplyTo);
    for (let i = 0; i < pending.length; i++) {
      if (similarity(pending[i].text, created.text) >= MATCH_THRESHOLD) { pick = i; break; }
    }
    if (pick === -1 && replyOk && (armed.inReplyTo || armed.chainTail)) pick = 0;
    if (pick === -1) return { match: null, armed };

    const exp = pending[pick];
    const rest = pending.slice(0, pick).concat(pending.slice(pick + 1));
    const next = rest.length ? Object.assign({}, armed, { expected: rest, chainTail: created.tweetId }) : null;
    return { match: { index: exp.index, tweetId: created.tweetId }, armed: next };
  }

  /**
   * Pull {tweetId, text, inReplyTo, screenName} out of a CreateTweet /
   * CreateNoteTweet GraphQL exchange. `requestBody` is the JSON the page
   * sent (its `tweet_text` is exactly what was in the composer);
   * `response` the parsed reply.
   */
  function parseCreateTweet(requestBody, response) {
    const vars = (requestBody && requestBody.variables) || {};
    const data = (response && response.data) || {};
    const holder = data.create_tweet || data.notetweet_create || data.create_note_tweet || null;
    let result = holder && holder.tweet_results && holder.tweet_results.result;
    if (result && result.tweet) result = result.tweet; // TweetWithVisibilityResults
    const tweetId = (result && result.rest_id) || null;
    if (!tweetId) return null;
    const legacy = result.legacy || {};
    const user = result.core && result.core.user_results && result.core.user_results.result;
    const screenName = (user && ((user.core && user.core.screen_name) || (user.legacy && user.legacy.screen_name))) || null;
    const noteText = result.note_tweet && result.note_tweet.note_tweet_results &&
      result.note_tweet.note_tweet_results.result && result.note_tweet.note_tweet_results.result.text;
    return {
      tweetId: String(tweetId),
      text: typeof vars.tweet_text === "string" ? vars.tweet_text : (noteText || legacy.full_text || ""),
      inReplyTo: (vars.reply && vars.reply.in_reply_to_tweet_id) || legacy.in_reply_to_status_id_str || null,
      screenName,
    };
  }

  function tweetUrl(screenName, tweetId) {
    return screenName ? `https://x.com/${screenName}/status/${tweetId}` : `https://x.com/i/web/status/${tweetId}`;
  }

  function statusIdFromPath(pathname) {
    const m = String(pathname || "").match(/\/status\/(\d+)/);
    return m ? m[1] : null;
  }

  const api = {
    mediaLabel, thumbLabel, kindLabel, ageLabel, sourceLabel, sourceLine,
    searchDrafts, groupDrafts, threadProgress, replyContext, buildFillPlan, composerIssues,
    base64ToBytes, createChunkAssembler,
    normalizeText, similarity, armFill, matchCreated, parseCreateTweet, tweetUrl, statusIdFromPath,
    MATCH_THRESHOLD, ARMED_TTL_MS,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  if (typeof window !== "undefined") {
    window.Orchestrator = window.Orchestrator || {};
    window.Orchestrator.xDraftsCore = api;
  }
})();
