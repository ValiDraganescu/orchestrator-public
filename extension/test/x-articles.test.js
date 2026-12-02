// Unit tests for the article logic (src/content/x-articles-core.js): the
// composer routes, the load plan, the post-load check, publish parsing,
// and how articles sort into the popup's groups. The content is the real
// first article as the app's converter produced it (the golden fixture of
// XArticleConverterTests).

"use strict";

const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const articles = require("../src/content/x-articles-core.js");
const drafts = require("../src/content/x-drafts-core.js");

const FIXTURE = path.join(__dirname, "..", "..", "Tests", "OrchestratorCoreTests", "Fixtures", "x-article-release-builds.expected.json");

function content() {
  const raw = JSON.parse(fs.readFileSync(FIXTURE, "utf8"));
  raw.blocks.forEach((b, i) => { b.key = `o${String(i).padStart(4, "0")}`; });
  return raw;
}

function media(id, name) {
  return { id, name, type: "image", mime: "image/jpeg", bytes: 1000 };
}

function articleDraft(extra) {
  return Object.assign({
    id: "xd_a1b2c3d4",
    kind: "article",
    title: "One Mac, One Rented Windows Box",
    status: "draft",
    article: {
      content: content(),
      header: media("m_h", "thumb.jpg"),
      has_header: true,
      image_count: 3,
      images: [
        { name: "pipeline", marker: "[IMAGE: pipeline]", alt: "One command on the Mac", media: media("m_1", "pipeline.jpg") },
        { name: "rounds", marker: "[IMAGE: rounds]", alt: "Eight builds", media: media("m_2", "rounds.jpg") },
        { name: "bill", marker: "[IMAGE: bill]", alt: "The monthly bill", media: media("m_3", "bill.jpg") },
      ],
    },
  }, extra || {});
}

/** What the bridge's snapshot returns for content loaded as is. */
function snapshotOf(raw) {
  return raw.blocks.map((b) => ({ type: b.type, text: b.text, entity: b.type === "atomic" ? "MARKDOWN" : null }));
}

/** The snapshot after every image went in at its marker and the markers went. */
function finishedSnapshot(raw) {
  const out = [];
  for (const b of raw.blocks) {
    if (articles.markerName(b.text) !== null) {
      out.push({ type: "atomic", text: " ", entity: "MEDIA" }, { type: "unstyled", text: "", entity: null });
      continue;
    }
    out.push({ type: b.type, text: b.text, entity: b.type === "atomic" ? "MARKDOWN" : null });
  }
  return out;
}

// -- Routes -------------------------------------------------------------------

test("article composer routes: new and edit", () => {
  assert.equal(articles.isArticleComposerPath("/compose/articles"), true);
  assert.equal(articles.isArticleComposerPath("/compose/articles/edit/1975"), true);
  assert.equal(articles.isArticleComposerPath("/compose/post"), false);
  assert.equal(articles.isArticleComposerPath("/me/articles"), false);
  assert.equal(articles.editIdFromPath("/compose/articles/edit/1975000000000000000"), "1975000000000000000");
  assert.equal(articles.editIdFromPath("/compose/articles"), null);
  assert.equal(articles.editUrl("42"), "https://x.com/compose/articles/edit/42");
});

// -- Load plan ----------------------------------------------------------------

test("load plan: title, raw content, header, images in marker order, expectations", () => {
  const plan = articles.buildArticleLoadPlan(articleDraft());
  assert.deepEqual(plan.problems, []);
  assert.equal(plan.title, "One Mac, One Rented Windows Box");
  assert.equal(plan.raw.blocks.length, 128);
  assert.equal(plan.header.id, "m_h");
  assert.deepEqual(plan.images.map((i) => [i.name, i.marker, i.media.id]),
    [["pipeline", "[IMAGE: pipeline]", "m_1"], ["rounds", "[IMAGE: rounds]", "m_2"], ["bill", "[IMAGE: bill]", "m_3"]]);
  assert.equal(plan.expect.markdown, 18);
  assert.equal(plan.expect.media, 3);
  assert.equal(plan.expect.texts.length, 128 - 18 - 3);
  assert.equal(plan.summary, "125 blocks · 18 code/table · 3 images · header");
  assert.deepEqual(articles.planFiles(plan).map((f) => [f.role, f.key]),
    [["header", "m_h"], ["image", "m_1"], ["image", "m_2"], ["image", "m_3"]]);
});

test("load plan reports a marker without an image and a draft without content", () => {
  const d = articleDraft();
  d.article.images.pop();
  assert.deepEqual(articles.buildArticleLoadPlan(d).problems, ["marker [IMAGE: bill] has no image in the draft"]);
  const bare = articleDraft();
  delete bare.article.content;
  assert.match(articles.buildArticleLoadPlan(bare).problems[0], /include_content/);
});

// -- Check --------------------------------------------------------------------

test("check passes once every image replaced its marker; stray empty paragraphs don't count", () => {
  const plan = articles.buildArticleLoadPlan(articleDraft());
  const r = articles.checkArticle(finishedSnapshot(plan.raw), plan);
  assert.deepEqual(r.problems, []);
  assert.equal(r.ok, true);
  assert.equal(r.report.markers, 0);
  assert.equal(r.report.bare, 0);
  assert.equal(r.report.ents.MEDIA, 3);
  assert.equal(r.report.ents.MARKDOWN, 18);
  assert.equal(r.report.empty, 3);
  assert.deepEqual(r.report.diffs, []);
  assert.match(articles.checkLine(r), /^Check passed · \d+ blocks · 18 code\/table · 3 images$/);
});

test("check right after the body loads: markers left, images missing", () => {
  const plan = articles.buildArticleLoadPlan(articleDraft());
  const r = articles.checkArticle(snapshotOf(plan.raw), plan);
  assert.equal(r.ok, false);
  assert.equal(r.report.markers, 3);
  assert.deepEqual(r.problems, ["3 image markers left (pipeline, rounds, bill)", "0 of 3 inline images in the editor"]);
});

test("check catches a blanked code block and edited text", () => {
  const plan = articles.buildArticleLoadPlan(articleDraft());
  const snap = finishedSnapshot(plan.raw);
  const atomic = snap.findIndex((b) => b.entity === "MARKDOWN");
  snap[atomic] = { type: "atomic", text: " ", entity: null };
  const para = snap.findIndex((b) => b.type === "unstyled" && b.text);
  snap[para] = Object.assign({}, snap[para], { text: snap[para].text + " typo" });
  const r = articles.checkArticle(snap, plan);
  assert.equal(r.ok, false);
  assert.equal(r.report.bare, 1);
  assert.equal(r.report.diffs.length >= 1, true);
  assert.match(r.problems.join("\n"), /without an entity/);
  assert.match(r.problems.join("\n"), /17 of 18 code blocks/);
  assert.match(r.problems.join("\n"), /text differs from the draft at block 1/);
});

// -- Publish ------------------------------------------------------------------

test("publish URL comes from the response's rest_id, else the editor's id", () => {
  const response = { data: { article_entity_publish: { result: { rest_id: "1976000000000000001" } } } };
  assert.equal(articles.publishedUrl(response, "/compose/articles/edit/1"), "https://x.com/i/article/1976000000000000001");
  assert.equal(articles.publishedUrl({ data: {} }, "/compose/articles/edit/1975"), "https://x.com/i/article/1975");
  assert.equal(articles.publishedUrl(null, "/compose/articles"), null);
  assert.equal(articles.PUBLISH_OPERATION.test("https://x.com/i/api/graphql/abc/ArticleEntityPublish"), true);
  assert.equal(articles.PUBLISH_OPERATION.test("https://x.com/i/api/graphql/abc/ArticleEntityUpdateContent"), false);
  assert.equal(articles.PUBLISH_OPERATION.test("https://x.com/i/api/graphql/abc/CreateTweet"), false);
});

// -- Lists ----------------------------------------------------------------------

test("articles: picker filter, labels and popup groups", () => {
  const list = [
    articleDraft({ id: "a", status: "draft" }),
    articleDraft({ id: "b", status: "loaded" }),
    articleDraft({ id: "c", status: "published" }),
    { id: "t", kind: "thread", status: "posting", post_count: 2 },
    { id: "p", kind: "post", status: "posted", post_count: 1 },
  ];
  assert.deepEqual(articles.openArticles(list).map((d) => d.id), ["a", "b"]);
  assert.equal(articles.articleLabel(list[0]), "Article · 3 images · header");
  assert.equal(drafts.kindLabel(list[0]), "Article");
  assert.equal(drafts.thumbLabel(list[0]), "article");
  const g = drafts.groupDrafts(list);
  assert.deepEqual(g.inProgress.map((d) => d.id), ["b", "t"]);
  assert.deepEqual(g.drafts.map((d) => d.id), ["a"]);
  assert.deepEqual(g.posted.map((d) => d.id), ["c", "p"]);
});
