---
description: Write a long-form X.com Article (the X Premium long-form feature) as a markdown file and save it as an Orchestrator article draft the user loads into x.com's editor. Use when the user asks for an "X article", "x.com article", "Twitter article", or a long-form post for X — NOT a thread of short posts. Produces a single flowing piece that conforms to X's Articles formatting and craft guidance.
argument-hint: "[topic / what the article is about]"
allowed-tools: Read, Write, Edit, Bash, Grep, Glob
---

Your task: write a **long-form X Article** as a markdown file, then save it as a draft with `x_create_article_draft`. The user loads the draft into x.com's article editor and publishes it.

The user invoked `/orc-x-article` with the following argument (it may be empty):

```
$ARGUMENTS
```

If the argument names a topic, write about that. If it's empty, ask the user what the article should be about and, where it matters, what it should make the reader think, feel or do.

# First: know what an X Article is

An **X Article** is X's *long-form* publishing feature: one flowing piece with a title, a header image and rich formatting. It is **not a thread** of 280-character posts (`1/`, `2/`, …). If the user wanted a thread, that's a different deliverable (`x_create_draft` with `kind: thread`), so confirm before writing.

From X's "About Articles" help page:

- **Who can publish:** X Premium, Premium+, Premium Business or Premium Organizations. Mention this once if the user may not know. You can write the article either way.
- **Where it lives:** the user's profile, under Articles. The composer is x.com/compose/articles.
- **Audience controls:** public or Subscribers-only. That choice belongs to the user.

# Formatting: call `x_article_format` first

`x_article_format` returns the exact markdown dialect Orchestrator converts into the editor's own blocks: headings, bold, lists, quotes, fenced code, tables, LaTeX and inline images. It also lists what gets flattened or dropped (inline code, links, italics, `###`, dividers, nesting), what is refused, and the header and inline image rules. Write to that spec; don't guess. In short:

- `# Title` first, then the body. `## ` headings, short paragraphs, `**bold**`, `-` / `1.` lists, `> ` quotes.
- Real code goes in fenced blocks with a language, and real data in `|` tables. Both become the editor's code and table blocks.
- An inline image is `![caption](path/name.jpg)` alone on its line. The header image is a separate 5:2 file (2000×800 recommended).
- Notes and sources go in an HTML comment at the end: everything from the first `<!--` on stays out of the article.

# Craft rules: apply ALL of these (X's own guidance)

1. **Start with a clear purpose.** Before writing, be able to say what the reader should think, feel or do afterwards, and who the piece is for. A sharp purpose keeps it focused.

2. **Nail the title and the hook.** A title must be *specific*, spark curiosity and promise value. Bad: "Tips for Better Productivity in 2026." Good: "Why 95% of Productivity Advice Fails." Pair it with a first sentence that hooks the reader and eases them in. Plan a header image (relevant and good to look at). X weights it for opens.

3. **Structure for skimming** (most readers are on mobile):
   - Short paragraphs, **2–4 lines at most**.
   - A subheading every **3–5 paragraphs**.
   - Bullets and numbered lists over walls of text.
   - **Bold the key insight in almost every section.** This is easy to forget. Don't.
   - One idea per paragraph.

4. **Develop a natural, recognizable voice.** Conversational, not lecture-hall. Use "you" and "your". The moment it sounds "professional", it gets boring. Bad: "Successful people always prioritize their tasks." Good: "You need to stop doing everything and focus on the 3 things that actually move the needle."

5. **Show, don't just tell.** Back every claim with evidence: a stat, a personal story, a before/after, a concrete example. Where it fits, suggest embedding the user's own X posts or Articles as live examples (they add those in the editor with Insert → Posts).

6. **Edit ruthlessly.** The first draft is for you; the next one is for the reader.
   - Cut **20–30%** of the words.
   - Remove filler: "very", "really", "in order to" and the like.
   - Read the whole thing out loud, or simulate it, and the awkward sentences jump out. If the project has the `/orc-use-audio` skill, have it read a paragraph back to catch clunky phrasing.

7. **Add visuals.** Images, screenshots, charts and code or tables where they carry real content. Well-formatted articles get more engagement.

8. **End with a strong close.** Don't fade out. Sum up the key points, ask a question that invites replies, or give a clear call to action or one tip to try right now.

# Grounding the content

- If the article is about work in *this* project, **read the actual source** before writing. Pull the real file names, flags, model ids, numbers and limitations from the repo so every claim is true. Inflated or invented specifics are worse than leaving them out.
- Separate what the thing *does* from what it *doesn't do yet*. Honest limitations read as credible and invite good replies.

# Output

1. Write the article to `docs/articles/<kebab-slug>.md` (create the folder if it's missing) unless the user names another path. Put its images in `docs/articles/<kebab-slug>/` and reference them relative to the markdown file (`<kebab-slug>/chart.jpg`).
2. Save the draft: `x_create_article_draft` with `markdown_path` and, if there is one, `header_image`. Read what comes back: the block counts by type, the MARKDOWN entity count (code blocks plus tables), the image markers and the **warnings**. Fix every warning you can in the markdown (inline code that now reads oddly, a link that should be spelled out, a `###` you meant as `##`), then call `x_update_article_draft` with the draft id to re-convert. A refusal lists every problem at once, so fix them all and call again.
3. Don't commit unless the user asks. Report in 2–3 lines: the angle you took, the draft id with its counts and any warnings left, and the header-image status. Note the Premium requirement if you haven't yet.
4. Tell the user how to publish: open x.com/compose/articles (Articles → Write), click the amber **Orchestrator drafts** button and pick the draft. The extension fills in the title, the body, the header and the inline images and shows a check result. The user reviews it in Preview and presses **Publish**. Publishing is always theirs. `x_get_draft` shows `loaded` (with the x.com edit link) and then `published`.
