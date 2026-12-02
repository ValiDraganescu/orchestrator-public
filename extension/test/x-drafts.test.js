// Unit tests for the X drafts pure logic (src/content/x-drafts-core.js):
// the fill plan, thread progress / reply context, media chunk reassembly,
// the posted-tweet matcher and the CreateTweet parser. Drafts use the app's
// wire shape (XDraftCommands.draftDict).

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const core = require("../src/content/x-drafts-core.js");

function post(index, text, media) {
  return { index, number: index + 1, text, media: media || [] };
}

function thread(posted) {
  return {
    id: "xd_7f3a0000",
    kind: "thread",
    title: "Agent tree thread",
    status: posted && posted.length ? (posted.length === 4 ? "posted" : "posting") : "draft",
    post_count: 4,
    created_at: "2026-10-12T06:00:00Z",
    created_by: { address: "launch-writer:1234abcd", agent: "launch-writer" },
    media_summary: { images: 2, gifs: 0, videos: 1 },
    preview: "I got tired of juggling Claude Code sessions",
    posts: [
      post(0, "I got tired of juggling Claude Code sessions across tabs.\nHow it works:", [
        { id: "m_1", name: "tree.png", mime: "image/png", type: "image", bytes: 10 },
        { id: "m_2", name: "demo.mp4", mime: "video/mp4", type: "video", bytes: 20 },
      ]),
      post(1, "Children inherit the parent's directory.", [{ id: "m_3", name: "cascade.png", mime: "image/png", type: "image", bytes: 5 }]),
      post(2, "Every project gets a control socket."),
      post(3, "What would you want an agent tree to do?"),
    ],
    posted: posted || [],
  };
}

const posted0 = { index: 0, number: 1, tweet_id: "100", url: "https://x.com/me/status/100" };
const posted1 = { index: 1, number: 2, tweet_id: "101", url: "https://x.com/me/status/101" };

// -- Fill plan --------------------------------------------------------------

test("whole-thread plan fills every post into consecutive composer slots", () => {
  const plan = core.buildFillPlan(thread(), { mode: "thread" });
  assert.deepEqual(plan.steps.map((s) => [s.index, s.slot]), [[0, 0], [1, 1], [2, 2], [3, 3]]);
  assert.deepEqual(plan.steps[0].media.map((m) => m.id), ["m_1", "m_2"]);
  assert.equal(plan.restAfter, 0);
  assert.equal(plan.summary, "4 posts · 3 media");
});

test("first-post plan fills only post 1 and says the rest wait for replies", () => {
  const plan = core.buildFillPlan(thread(), { mode: "first" });
  assert.equal(plan.steps.length, 1);
  assert.equal(plan.steps[0].index, 0);
  assert.equal(plan.restAfter, 3);
  assert.equal(plan.summary, "post 1 of 4, the rest wait for your replies · 2 media");
});

test("plans skip posts that are already out", () => {
  const plan = core.buildFillPlan(thread([posted0]), { mode: "thread" });
  assert.deepEqual(plan.steps.map((s) => s.index), [1, 2, 3]);
  assert.equal(plan.steps[0].slot, 0);
});

// -- Composer readiness -----------------------------------------------------

function filledSnapshot() {
  const plan = core.buildFillPlan(thread(), { mode: "thread" });
  return {
    plan,
    snapshot: {
      postEnabled: true,
      posts: plan.steps.map((s) => ({ text: s.text, media: s.media.length, uploading: false })),
    },
  };
}

test("a composer that matches the plan with Post enabled is ready", () => {
  const { plan, snapshot } = filledSnapshot();
  assert.deepEqual(core.composerIssues(snapshot, plan), { ready: true, issues: [] });
});

test("an empty post blocks and is named, as x.com disables Post all for it", () => {
  const { plan, snapshot } = filledSnapshot();
  snapshot.posts[3] = { text: "", media: 0, uploading: false };
  snapshot.postEnabled = false;
  const r = core.composerIssues(snapshot, plan);
  assert.equal(r.ready, false);
  assert.deepEqual(r.issues.map((i) => [i.post, i.blocking]), [[4, true]]);
  assert.match(r.issues[0].text, /Post 4 is empty/);
});

test("media on the wrong post and a missing post are reported (a second fill's mess)", () => {
  const { plan, snapshot } = filledSnapshot();
  snapshot.posts[1].media = 2;
  snapshot.posts.pop();
  const r = core.composerIssues(snapshot, plan);
  assert.equal(r.ready, false);
  assert.deepEqual(r.issues.map((i) => i.text), [
    "Post 2 has 2 media items; the draft's post 2 has 1.",
    "The composer has 3 posts; the draft has 4.",
  ]);
  assert.ok(r.issues.every((i) => !i.blocking));
});

test("uploads block; an unexplained disabled Post button is still said", () => {
  const { plan, snapshot } = filledSnapshot();
  snapshot.posts[0].uploading = true;
  snapshot.postEnabled = false;
  assert.deepEqual(core.composerIssues(snapshot, plan).issues.map((i) => i.post), [1]);
  snapshot.posts[0].uploading = false;
  const r = core.composerIssues(snapshot, plan);
  assert.deepEqual(r.issues.map((i) => [i.post, i.blocking]), [[null, true]]);
  assert.match(r.issues[0].text, /Post button is disabled/);
});

test("text that isn't the draft's post is flagged", () => {
  const { plan, snapshot } = filledSnapshot();
  snapshot.posts[2].text = "something else entirely";
  assert.deepEqual(core.composerIssues(snapshot, plan).issues.map((i) => i.text), ["Post 3 doesn't hold the draft's post 3."]);
});

test("reply plan carries exactly the chosen post", () => {
  const plan = core.buildFillPlan(thread([posted0]), { mode: "reply", index: 2 });
  assert.deepEqual(plan.steps.map((s) => s.index), [2]);
  assert.equal(plan.summary, "post 3 of 4");
});

test("a single post draft fills one post whatever the mode", () => {
  const d = { id: "xd_1", kind: "post", title: "t", posts: [post(0, "hello")], posted: [] };
  assert.equal(core.buildFillPlan(d, { mode: "thread" }).steps.length, 1);
  assert.equal(core.buildFillPlan(d, { mode: "thread" }).summary, "1 post");
});

// -- Thread progress + reply context -----------------------------------------

test("thread progress marks posted, next and remaining posts", () => {
  const p = core.threadProgress(thread([posted0]));
  assert.equal(p.label, "1 of 4 posted");
  assert.equal(p.nextIndex, 1);
  assert.equal(p.nextNumber, 2);
  assert.deepEqual(p.dots, ["posted", "next", "todo", "todo"]);
  assert.deepEqual(p.chips.map((c) => [c.number, c.next]), [[2, true], [3, false], [4, false]]);
  assert.equal(p.lastPosted.tweet_id, "100");
  assert.equal(p.done, false);
});

test("thread progress handles a post recorded out of order", () => {
  const p = core.threadProgress(thread([{ index: 2, tweet_id: "102", url: "u" }]));
  assert.equal(p.nextIndex, 0);
  assert.equal(p.lastPosted.index, 2);
});

test("reply context: fill on the last posted post, continue on an earlier one, done at the end", () => {
  assert.equal(core.replyContext(thread([posted0]), 0).mode, "fill");
  const c = core.replyContext(thread([posted0, posted1]), 0);
  assert.equal(c.mode, "continue");
  assert.equal(c.continueUrl, posted1.url);
  const all = [0, 1, 2, 3].map((i) => ({ index: i, tweet_id: String(100 + i), url: `u${i}` }));
  assert.equal(core.replyContext(thread(all), 3).mode, "done");
});

// -- Labels, search, grouping -------------------------------------------------

test("labels match the design copy", () => {
  const d = thread();
  assert.equal(core.kindLabel(d), "Thread · 4");
  assert.equal(core.mediaLabel(d), "2 images · 1 video");
  assert.equal(core.mediaLabel({ media_summary: {} }), "text only");
  assert.equal(core.thumbLabel(d), "3 media");
  assert.equal(core.sourceLabel(d), "agent launch-writer");
  assert.equal(core.sourceLabel({ created_by: { address: "agent" } }), "you");
  const now = Date.parse("2026-10-12T08:00:00Z");
  assert.equal(core.ageLabel("2026-10-12T07:35:00Z", now), "25m ago");
  assert.equal(core.ageLabel("2026-10-12T06:00:00Z", now), "2h ago");
  assert.equal(core.ageLabel("2026-10-11T06:00:00Z", now), "yesterday");
  assert.equal(core.sourceLine(d, now), "agent launch-writer · 2h ago");
});

test("search matches title, preview and source; grouping splits by status", () => {
  const a = thread();
  const b = Object.assign(thread([posted0]), { id: "xd_b", title: "Bookmarks import fix", preview: "resumes" });
  const c = Object.assign(thread([0, 1, 2, 3].map((i) => ({ index: i, tweet_id: String(i), url: "u" }))), { id: "xd_c", status: "posted" });
  assert.deepEqual(core.searchDrafts([a, b], "bookmarks").map((d) => d.id), ["xd_b"]);
  assert.deepEqual(core.searchDrafts([a, b], "launch-writer tired").map((d) => d.id), [a.id]);
  assert.equal(core.searchDrafts([a, b], "  ").length, 2);
  const g = core.groupDrafts([a, b, c]);
  assert.deepEqual([g.inProgress.length, g.drafts.length, g.posted.length], [1, 1, 1]);
});

// -- Chunk reassembly ---------------------------------------------------------

function chunksOf(bytes, size) {
  const out = [];
  for (let off = 0; off < bytes.length; off += size) {
    const part = bytes.subarray(off, off + size);
    out.push({ offset: off, length: part.length, total: bytes.length, done: off + part.length >= bytes.length,
      mime: "video/mp4", name: "demo.mp4", data_b64: Buffer.from(part).toString("base64") });
  }
  return out;
}

test("chunk assembler rebuilds the file byte for byte", async () => {
  const bytes = new Uint8Array(1_300_000).map((_, i) => (i * 7) % 256);
  const asm = core.createChunkAssembler();
  for (const c of chunksOf(bytes, 512 * 1024)) asm.add(c);
  assert.equal(asm.done, true);
  assert.equal(asm.progress, 1);
  assert.deepEqual(asm.bytes(), bytes);
  const blob = asm.blob();
  assert.equal(blob.type, "video/mp4");
  assert.equal(blob.size, bytes.length);
  assert.deepEqual(new Uint8Array(await blob.arrayBuffer()), bytes);
});

test("chunk assembler refuses gaps, size changes and bad lengths", () => {
  const bytes = new Uint8Array(100).fill(1);
  const [a, b] = chunksOf(bytes, 60);
  const gap = core.createChunkAssembler();
  assert.throws(() => gap.add(b), /expected offset 0/);
  const changed = core.createChunkAssembler();
  changed.add(a);
  assert.throws(() => changed.add(Object.assign({}, b, { total: 999 })), /size changed/);
  const lying = core.createChunkAssembler();
  assert.throws(() => lying.add(Object.assign({}, a, { length: 61 })), /expected 61/);
  const progress = core.createChunkAssembler();
  progress.add(a);
  assert.equal(progress.nextOffset, 60);
  assert.equal(progress.done, false);
});

// -- Posted-tweet matching ----------------------------------------------------

test("whole-thread posting records every post in order, tolerating edits", () => {
  const plan = core.buildFillPlan(thread(), { mode: "thread" });
  let armed = core.armFill(plan);
  const events = [
    { tweetId: "100", text: plan.steps[0].text, inReplyTo: null },
    { tweetId: "101", text: "Children inherit the parent's working directory!", inReplyTo: "100" }, // edited
    { tweetId: "102", text: "totally rewritten by the user", inReplyTo: "101" }, // chain continuation
    { tweetId: "103", text: plan.steps[3].text, inReplyTo: "102" },
  ];
  const got = [];
  for (const e of events) {
    const r = core.matchCreated(armed, e);
    got.push(r.match && [r.match.index, r.match.tweetId]);
    armed = r.armed;
  }
  assert.deepEqual(got, [[0, "100"], [1, "101"], [2, "102"], [3, "103"]]);
  assert.equal(armed, null, "exhausted once every post is matched");
});

test("an unrelated post doesn't match a fresh compose fill", () => {
  const armed = core.armFill(core.buildFillPlan(thread(), { mode: "first" }));
  const r = core.matchCreated(armed, { tweetId: "9", text: "lunch was great", inReplyTo: null });
  assert.equal(r.match, null);
  assert.equal(r.armed, armed, "stays armed for the real post");
});

test("a reply fill matches the reply to the armed post even when reworded", () => {
  const armed = core.armFill(core.buildFillPlan(thread([posted0]), { mode: "reply", index: 1 }), { inReplyTo: "100" });
  assert.equal(core.matchCreated(armed, { tweetId: "5", text: "other words", inReplyTo: "77" }).match, null);
  const r = core.matchCreated(armed, { tweetId: "101", text: "other words", inReplyTo: "100" });
  assert.deepEqual(r.match, { index: 1, tweetId: "101" });
  assert.equal(r.armed, null);
});

test("armed fills expire", () => {
  const armed = core.armFill(core.buildFillPlan(thread(), { mode: "first" }));
  const later = armed.armedAt + core.ARMED_TTL_MS + 1;
  const r = core.matchCreated(armed, { tweetId: "1", text: thread().posts[0].text }, later);
  assert.equal(r.match, null);
  assert.equal(r.armed, null);
});

test("similarity ignores URLs, case and spacing", () => {
  assert.equal(core.similarity("Hello  World https://t.co/x", "hello world"), 1);
  assert.ok(core.similarity("a b c d", "a b c e") >= 0.7);
  assert.ok(core.similarity("a b c d", "w x y z") < core.MATCH_THRESHOLD);
});

// -- CreateTweet parsing ------------------------------------------------------

test("parses CreateTweet: id, composer text, reply target, handle", () => {
  const body = { variables: { tweet_text: "Children inherit", reply: { in_reply_to_tweet_id: "100", exclude_reply_user_ids: [] } } };
  const response = { data: { create_tweet: { tweet_results: { result: {
    rest_id: "101",
    core: { user_results: { result: { legacy: { screen_name: "escu__valentin" } } } },
    legacy: { full_text: "Children inherit https://t.co/abc", in_reply_to_status_id_str: "100" },
  } } } } };
  assert.deepEqual(core.parseCreateTweet(body, response),
    { tweetId: "101", text: "Children inherit", inReplyTo: "100", screenName: "escu__valentin" });
  assert.equal(core.tweetUrl("escu__valentin", "101"), "https://x.com/escu__valentin/status/101");
  assert.equal(core.tweetUrl(null, "101"), "https://x.com/i/web/status/101");
});

test("parses CreateNoteTweet and visibility-wrapped results; ignores errors", () => {
  const note = { data: { notetweet_create: { tweet_results: { result: { __typename: "TweetWithVisibilityResults", tweet: {
    rest_id: "555", core: { user_results: { result: { core: { screen_name: "me" } } } }, legacy: {},
    note_tweet: { note_tweet_results: { result: { text: "a long premium post" } } },
  } } } } } };
  assert.deepEqual(core.parseCreateTweet(null, note), { tweetId: "555", text: "a long premium post", inReplyTo: null, screenName: "me" });
  assert.equal(core.parseCreateTweet({}, { errors: [{ message: "duplicate" }] }), null);
});

test("status id from a post path", () => {
  assert.equal(core.statusIdFromPath("/escu__valentin/status/1850000000000000001"), "1850000000000000001");
  assert.equal(core.statusIdFromPath("/home"), null);
});
