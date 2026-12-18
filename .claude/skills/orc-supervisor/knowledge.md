# The knowledge base

The knowledge base is what the project knows about itself: how its parts work, where things live, the platform facts someone measured, and the traps someone fell into. Every agent reads it before working and writes to it before finishing, so the next agent doesn't learn the same thing twice.

It lives in `<docs>/knowledge/` (`docs_info` → `knowledge_path`). The user reads it in the Knowledge tool window.

## What goes in, and what doesn't

| Goes in the knowledge base | Goes elsewhere |
|---|---|
| How a part of the system works, end to end | A feature's decisions: its `decisions.md` |
| Where something lives (a config, a binding, a secret's name) | Open bugs and limits: the feature's `resolved-issues.md` |
| A platform fact, with how and when it was checked | The user's preferences about how you work: your memory |
| A trap and how to avoid it | Rules every agent must follow: `CLAUDE.md` |
| A procedure someone will repeat (rotate a key, add a customer) | Anything the code or git history already says plainly |

A document states what is true now. When a decision or an issue thread produces a lasting fact, write the fact here and link the thread for its history.

## One document, one topic

- **One topic per document.** When you find yourself writing a second `##` about something else, that is a second document. Split it and link the two.
- **The file name is the topic**, in kebab-case: `deploy-rollout.md`, `batch-limits.md`. It never changes once other documents link to it.
- **Short.** Most documents fit on one screen. Lead with the answer, then the detail.
- **Front matter**, every document:

  ```
  ---
  summary: One sentence: the question this document answers.
  area: deploy
  ---
  # Deploy rollout
  ```

  `summary` is the line agents see in the index, so write it as the answer someone would search for. `area` groups the index (`deploy`, `api`, `local-dev`, `tooling`…); reuse an existing area before adding one.

## Links

- **Link every related document**, inline where the text mentions it: `the [rollout](deploy-rollout.md) retries…`. Link to a section with `deploy-rollout.md#retries`.
- **Link the source** of a fact: the code path (`src/lib/…`), a feature's decision (`../features/<feature>/decisions.md#d4`), or the vendor's page.
- A document no other document links to is hard to find. When you add one, link it from at least one related document.
- The Knowledge tool window shows **Linked from** under each document, so you never maintain backlinks by hand.

## The index

`knowledge/INDEX.md` lists every document, one line each, grouped by area. The app generates it: never edit it by hand. Every agent the app starts gets it in its prompt.

## Tools

| Tool | Does |
|---|---|
| `docs_kb_search { query }` | Ranked documents, best first. |
| `docs_kb_show { slug }` | The document, then what links to it. |
| `docs_kb_new { slug, title, summary, area }` | Creates the document with its front matter. |
| `docs_check` | The knowledge base's problems: broken links, a missing summary, area or title, a stale index; it warns about a document with no links. |
| `docs_kb_usage { session?, days? }` | What an agent searched for and opened, and whether it read before its first code edit. |

Edit an existing document as a plain file under `<docs>/knowledge/`.

## The routine, for every agent

1. **Before you start**, read the index entries your work touches, and search for its words. Read what you find.
2. **While you work**, when a document turns out wrong or incomplete, fix it right then.
3. **Before you finish**, ask: what did I have to find out that the next agent would also need? Write each answer down: update the document that owns the topic, or create one with `docs_kb_new`, and link it from the related documents. Then call `docs_check` and fix what it reports.
4. **Edit in place** in the docs folder, from any worktree. Never a copy in your worktree, never git in that folder: the app commits.
5. **Report** the documents you added or changed in your result, one line each.

The supervisor follows this routine on every slice and checks it in [verify.md](verify.md).
