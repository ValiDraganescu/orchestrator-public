// === Orchestrator X drafts: article logic (pure) ===
// No DOM, no extension APIs: where we are (the article composer routes),
// the load plan for an article draft, the post-load check, publish
// parsing and labels. Loaded as a content script on x.com, by the popup,
// and by node tests (module.exports). Drafts are the app's wire shape
// (XDraftCommands.draftDict with `article`, content from
// x_get_draft include_content).

(function () {
  const MARKER_PREFIX = "[IMAGE: ";

  function marker(name) {
    return `${MARKER_PREFIX}${name}]`;
  }

  function markerName(text) {
    const t = String(text || "");
    return t.startsWith(MARKER_PREFIX) && t.endsWith("]") ? t.slice(MARKER_PREFIX.length, -1) : null;
  }

  // -- Routes --------------------------------------------------------------

  /** x.com/compose/articles and …/compose/articles/edit/<id>. */
  function isArticleComposerPath(pathname) {
    return /^\/compose\/articles(\/|$)/.test(String(pathname || ""));
  }

  function editIdFromPath(pathname) {
    const m = String(pathname || "").match(/^\/compose\/articles\/edit\/(\d+)/);
    return m ? m[1] : null;
  }

  function editUrl(id) {
    return `https://x.com/compose/articles/edit/${id}`;
  }

  // -- Drafts ------------------------------------------------------------------

  function isArticle(draft) {
    return !!draft && draft.kind === "article";
  }

  /** Article drafts the article composer offers (not yet published). */
  function openArticles(drafts) {
    return (drafts || []).filter((d) => isArticle(d) && d.status !== "published");
  }

  /** "Article · 3 images · header" */
  function articleLabel(draft) {
    const a = (draft && draft.article) || {};
    const parts = ["Article"];
    const n = a.image_count || 0;
    if (n) parts.push(`${n} image${n === 1 ? "" : "s"}`);
    if (a.has_header) parts.push("header");
    return parts.join(" · ");
  }

  function articleStatusLabel(draft) {
    if (draft.status === "published") return "Published";
    if (draft.status === "loaded") return "Loaded in x.com's editor";
    return "Draft";
  }

  // -- Load plan ---------------------------------------------------------------

  /**
   * What to put where, from a draft fetched with include_content:
   * title, the raw editor content, the header and the inline images in
   * marker order, plus what `checkArticle` expects afterwards. `problems`
   * is non-empty when the draft can't be loaded as is.
   */
  function buildArticleLoadPlan(draft) {
    const a = (draft && draft.article) || {};
    const raw = a.content || { blocks: [], entity_map: [] };
    const problems = [];
    if (!a.content) problems.push("the draft came without its content (x_get_draft include_content)");
    const byName = new Map((a.images || []).map((img) => [img.name, img]));
    const images = [];
    for (const b of raw.blocks || []) {
      const name = markerName(b.text);
      if (name === null) continue;
      const img = byName.get(name);
      if (!img) { problems.push(`marker ${marker(name)} has no image in the draft`); continue; }
      images.push({ name, marker: marker(name), alt: img.alt || "", media: img.media });
    }
    const texts = (raw.blocks || []).filter((b) => b.type !== "atomic" && markerName(b.text) === null).map((b) => b.text);
    const markdown = (raw.entity_map || []).length;
    const parts = [`${(raw.blocks || []).length - images.length} blocks`];
    if (markdown) parts.push(`${markdown} code/table`);
    if (images.length) parts.push(`${images.length} image${images.length === 1 ? "" : "s"}`);
    if (a.header) parts.push("header");
    return {
      draftId: draft && draft.id,
      title: (draft && draft.title) || "",
      raw,
      header: a.header || null,
      images,
      expect: { texts, markdown, media: images.length },
      summary: parts.join(" · "),
      problems,
    };
  }

  /** Every file the load downloads, in the order it uses them. */
  function planFiles(plan) {
    const out = [];
    if (plan.header) out.push({ key: plan.header.id, label: `header · ${plan.header.name}`, media: plan.header, role: "header" });
    for (const img of plan.images) out.push({ key: img.media.id, label: `${img.name} · ${img.media.name}`, media: img.media, role: "image", image: img });
    return out;
  }

  // -- Check ---------------------------------------------------------------

  /**
   * Compare the editor (a bridge snapshot: `[{type, text, entity}]`, where
   * entity is the atomic block's entity type or null) with the plan.
   * md2draft's `check`: no markers left, no atomic without an entity, one
   * MEDIA per inline image, MARKDOWN = the converter's, and every text
   * block equal to the source. Empty paragraphs (the editor leaves one
   * after an inserted image) are counted, not diffed.
   */
  function checkArticle(snapshot, plan) {
    const blocks = snapshot || [];
    const types = {};
    const ents = {};
    let bare = 0;
    for (const b of blocks) {
      types[b.type] = (types[b.type] || 0) + 1;
      if (b.type === "atomic") {
        if (!b.entity) bare++;
        else ents[b.entity] = (ents[b.entity] || 0) + 1;
      }
    }
    const markers = blocks.filter((b) => markerName(b.text) !== null).map((b) => markerName(b.text));
    const textBlocks = blocks.filter((b) => b.type !== "atomic" && markerName(b.text) === null);
    const empty = textBlocks.filter((b) => b.type === "unstyled" && b.text === "").length;
    const cur = textBlocks.filter((b) => !(b.type === "unstyled" && b.text === "")).map((b) => b.text);
    const src = plan.expect.texts;
    const diffs = [];
    for (let i = 0; i < Math.max(cur.length, src.length) && diffs.length < 3; i++) {
      if (cur[i] !== src[i]) diffs.push({ i, src: (src[i] || "").slice(0, 60), cur: (cur[i] || "").slice(0, 60) });
    }
    const media = ents.MEDIA || 0;
    const markdown = ents.MARKDOWN || 0;
    const problems = [];
    if (markers.length) problems.push(`${markers.length} image marker${markers.length === 1 ? "" : "s"} left (${markers.join(", ")})`);
    if (bare) problems.push(`${bare} atomic block${bare === 1 ? "" : "s"} without an entity (a code block or table went blank)`);
    if (media !== plan.expect.media) problems.push(`${media} of ${plan.expect.media} inline images in the editor`);
    if (markdown !== plan.expect.markdown) problems.push(`${markdown} of ${plan.expect.markdown} code blocks/tables in the editor`);
    if (diffs.length) problems.push(`text differs from the draft at block ${diffs[0].i + 1}: “${diffs[0].cur}” vs “${diffs[0].src}”`);
    return {
      ok: problems.length === 0,
      problems,
      report: { blocks: blocks.length, types, ents, bare, markers: markers.length, empty, diffs },
    };
  }

  function checkLine(result) {
    const r = result.report;
    const head = `${r.blocks} blocks · ${r.ents.MARKDOWN || 0} code/table · ${r.ents.MEDIA || 0} images`;
    return result.ok ? `Check passed · ${head}` : `Check: ${result.problems.join("; ")}`;
  }

  // -- Publish -----------------------------------------------------------------

  /** First `rest_id` anywhere in a GraphQL response, depth-first. */
  function findRestId(node, depth) {
    if (!node || typeof node !== "object" || (depth || 0) > 12) return null;
    if (typeof node.rest_id === "string" && /^\d+$/.test(node.rest_id)) return node.rest_id;
    for (const v of Object.values(node)) {
      const hit = findRestId(v, (depth || 0) + 1);
      if (hit) return hit;
    }
    return null;
  }

  /**
   * An observed article publish → the URL to record. The article id comes
   * from the response's `rest_id`, else from the editor's URL. The
   * operation name and the payload shape are UNVERIFIED (no live capture).
   */
  function publishedUrl(response, editPath) {
    const id = findRestId(response) || editIdFromPath(editPath);
    return id ? `https://x.com/i/article/${id}` : null;
  }

  /** x.com GraphQL operations that publish an article (UNVERIFIED names). */
  const PUBLISH_OPERATION = /\/graphql\/[^/]+\/(\w*Article\w*Publish\w*|\w*Publish\w*Article\w*)(\?|$)/;

  const api = {
    MARKER_PREFIX, marker, markerName,
    isArticleComposerPath, editIdFromPath, editUrl,
    isArticle, openArticles, articleLabel, articleStatusLabel,
    buildArticleLoadPlan, planFiles, checkArticle, checkLine,
    findRestId, publishedUrl, PUBLISH_OPERATION,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  if (typeof window !== "undefined") {
    window.Orchestrator = window.Orchestrator || {};
    window.Orchestrator.xArticlesCore = api;
  }
})();
