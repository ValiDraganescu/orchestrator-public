# PRDs and tasks live in app-global SQLite, not git-tracked files

> **Obsolete in part (2026-10-05):** `kanban.sqlite` and the PRD tools were removed. The principle — agent-visible work state lives in an app-global, project-id-scoped SQLite store, never in a git-tracked tree, so every worktree sees the same queue — carried on as the Factory queue in `factory.sqlite` until the Factory was removed (2026-11-05); it still holds for `pull-requests.sqlite`, `security.sqlite` and the other app-global stores.

**Status:** Accepted. **Supersedes the file-on-disk premise of [ADR_0002](0002-kanban-authoritative-prd-storage.md) and [ADR_0005](0005-mcp-stage-transition-tools.md).** Their analysis of *who* performs stage moves and *why a worktree must not stamp its own copy* remains valid and is the proximate reason this ADR exists; only the storage substrate (filesystem under `.orchestrator/prds/`) is replaced.

PRD and task pipeline state moves out of `<projectRoot>/.orchestrator/prds/` and `<projectRoot>/.orchestrator/tasks/` into an app-global SQLite store at `~/Library/Application Support/Orchestrator/kanban.sqlite`, with a `project_id` column scoping every row (same precedent as the **Knowledge base**'s `knowledge.sqlite`). The **Main checkout** is no longer the storage substrate; it remains the resolution anchor for project identity (`RootProject.id`) and for the code worktrees merge into, but it stops carrying kanban state at all. PRD/task bodies are one `TEXT` column each; edits from any worktree are immediately visible across every other worktree because there is only ever one body in existence. Agents read and write through a small set of typed MCP tools — `list_prds`, `read_prd`, `create_prd`, `update_prd_body`, `move_prd`, `delete_prd` plus task equivalents — never via SQL, never via the filesystem.

## Why this overrules the file-storage premise of ADR_0002 / ADR_0005

ADR_0005 solved the "PM in a worktree stamps its own copy" failure mode by making the Orchestrator app perform every `mv` against the **Main checkout** over the project-keyed control socket. That fix is *structurally* correct — the PM cannot stamp the wrong tree — and it shipped. But it introduces a new failure mode that only becomes load-bearing under parallel-PM workloads (the **Foreman** soft cap of three concurrent PMs):

**Every `move_prd` call dirties the Main checkout on the default branch.** `.orchestrator/prds/` is git-tracked, so a stage stamp is a `git mv` between folders. The merge agent's **Clean-main-checkout precondition** rejects any merge against a dirty tree; with three PMs in flight, the Main checkout is almost continuously dirty with stage-transition renames sitting on the default branch (where no real work is being committed). The merge queue stalls behind a tree that has no clean window. Stashing those renames around each merge is exactly the cross-domain "stashed work vs merge result" hazard the precondition was written to forbid.

Three options were considered for breaking the deadlock — `.orchestrator/prds/` is git-tracked, agents move files, files dirty the tree:

- **Gitignore `.orchestrator/prds/`, keep files** — rejected. Files would survive but stop being version-controlled artifacts; the dual-use of "PRD file is also a markdown doc the user reads in the sidebar" is preserved, but every cross-machine workflow (clone the repo, open elsewhere) starts with an empty board. Same fragility as the file-as-DB world — race conditions on `mv`, no schema enforcement on PRD shape, no transactional list operations, and the move would still need the `move_prd` MCP tool to land in the right project's directory.
- **Stage-as-field-not-folder, overwrite-in-place** — rejected. A stage stamp would no longer be a rename but it would still be a content edit on a tracked file. Smaller dirty diff, same precondition violation. Saves nothing.
- **Move kanban state to app-global SQLite, agents speak typed MCP tools** — chosen. Stage stamps and body edits are SQLite writes; the Main checkout's working tree is never touched by the kanban. The merge agent's precondition stays meaningful for *code* work only. The **Knowledge base** already runs this pattern (`~/Library/Application Support/Orchestrator/knowledge.sqlite`), so the persistence stack is precedent, not invention.

The cost is one we explicitly accept: we're duplicating Claude Code's `Read`/`Edit`/`Grep`/`Glob` surface for *this one data type*. The duplication is bounded — PRD/task bodies only; everything else (code, skills, subagents, ADRs, CONTEXT.md, handoffs) stays as files where the native tools are king. In exchange, the kanban becomes structurally consistent across all worktrees with zero filesystem coordination, and the **Default-branch exclusivity** + **Clean-main-checkout precondition** invariants stop fighting the kanban.

## Why a single SQL-shaped MCP tool was rejected

An obvious alternative surface — "one `execute_query` tool, agent writes SQL, translator routes to `PRDStore` methods" — was considered and rejected for the same structural-safety reason that drove ADR_0005's chosen design. Typed tools encode the project-resolution and stage-transition guardrails (`to_stage: done` refusal, `RootProject.cwd` resolution from the listener) at the tool boundary; a SQL-string surface pushes those back into string-parse rules in the translator and gives the agent freedom to write any string. The PRD_17 duplication failure was exactly "agent constructed a wrong string when a typed tool would have refused" — re-introducing a string-shaped surface here would re-open the same class of bug one layer up.

## Considered alternatives — broader, beyond storage

- **Per-project SQLite at `<projectRoot>/.orchestrator/kanban.sqlite`** — rejected. Travels with the repo, doesn't survive a project-dir rename without state-sync work, and brings the "binary file near git" footgun (accidental commit, merge conflict on a binary). The app-global file matches `knowledge.sqlite` and inherits the existing **Project-keyed transport** model — the `project_id` column does the work the directory layout used to do, with the same `RootProject.id` key.
- **Body as multiple-row `prd_sections` table** — rejected. Forces a schema on PRD shape; the existing freeform sectioning (`Solution`, `Implementation Decisions`, `Out of Scope`, `Acceptance Criteria`, plus whatever the PRD author invents) is a feature; a section-per-row table either constrains that or degenerates into a flat key-value store. A single `body_md TEXT` column matches today's mental model exactly.
- **Optimistic-concurrency `version` column on body edits / append-only revision history** — rejected for v1. Each PRD is owned by one PM at a time; concurrent edits to the same body are rare. Last-write-wins on `updated_at` is acceptable; the door stays open to add a revisions table later (purely additive) if a real "PM stomped on the human's edit" incident occurs.
- **Migrate existing PRDs by hard cutover (abandon `.orchestrator/prds/`)** — rejected. Open PRDs are real work the user is mid-flight on; the import is cheap and idempotent.

## Migration

On first launch after the change, for each `RootProject`:

1. If `<projectRoot>/.orchestrator/prds/` exists **and** `kanban.sqlite` has no rows for this `project_id`, import every PRD and task file:
   - `key` = filename without `.md`.
   - `kind` = `feature` (`PRD_`-prefixed) or `fix` (`fix-`-prefixed).
   - `stage` = parent folder name.
   - `body_md` = file contents.
   - For tasks: `prd_key` = parent dir name under `tasks/`.
2. Move imported files into `<projectRoot>/.orchestrator/legacy/<ISO8601>/` (preserves the on-disk record so the user can sanity-check before deleting).
3. Idempotent: if SQLite already has rows for this `project_id`, the importer is a no-op.

The legacy directory is gitignored. Users delete it by hand once they've satisfied themselves the import is good.

## Replaced and removed concepts

- **PRD stage folders** (`triage/`, `todo/`, `in-progress/`, `qa/`, `done/`) — gone from disk; encoded as the `stage` column.
- **Task stage folders** — gone from disk; encoded on the `tasks` row.
- **`PRDStore.effectiveProjectPath(forCwd:)`** longest-prefix match — gone; project identity comes from `RootProject.id` via the project-keyed control socket, exactly as `move_prd` already resolves it today.
- **PRD `runPMTargetURL` (absolute file URL)** — replaced by `runPMTargetKey: String` (the PRD/task key). The kanban's **AI Working strip** derivation compares keys instead of URLs.
- **`PRDRef.url`** as the PRD identity — replaced by `(project_id, key)`.
- **The "PRDs as files in the sidebar Files-mode tree"** affordance — gone. The kanban viewer pane is the only PRD/task surface in the sidebar.
- **`.orchestrator/prds/` and `.orchestrator/tasks/`** — removed from `ProjectInitializer`'s seeding; the importer creates `legacy/` on demand only.

## Why this is hard to reverse

Reverting to file storage means: re-introducing stage folders on disk, re-teaching `move_prd` to do filesystem moves, reconciling the SQLite-stored bodies (which may have diverged from any legacy on-disk copy) against whatever the user chose to keep, and re-introducing the **Clean-main-checkout precondition** deadlock under parallel PMs. The migration is one-way in practice. The decision becomes load-bearing for every future feature that touches PRD/task state — the **Foreman**'s queue scan, the dispatcher's stamp step, the merge agent's verification — none of which can fall back to file reads after this lands.

## Dependency on project-keyed transport

The `project_id` scoping of every SQLite row depends on the Orchestrator app resolving the caller's `RootProject` from the project-keyed control socket — the same dependency ADR_0005 records. Breaking project-keyed transport silently mis-scopes every kanban query.
