# Worktree merge-back is a `Bash`-driven skill, not an MCP tool

> **Obsolete (2026-10-05):** the merge agent and `/orc-merge-worktree` skill were removed. Merges are done in-app by `Worktrees.mergeAndCleanup` — from the worktree cleanup sheet.

**Status:** accepted

After a **PM** reports `result` (its **PRD** reached `qa/`), the **Foreman** spawns a **merge agent** to integrate that PM's **worktree** branch into the **Project default branch**. The obvious symmetry with **ADR-0006** — which ships `create_worktree` as an MCP tool so the Foreman can provision a worktree — suggests merge-back should also be an MCP tool. We deliberately do **not** do that: `/orc-merge-worktree` is a seeded project skill the merge agent runs entirely through `Bash`.

The asymmetry is grounded in what each operation needs. `create_worktree` *had* to be an MCP tool (ADR-0006) because it composes Swift-only side effects a prompt cannot replicate — `Worktrees.create` + `ProjectInitializer.initialize` (writes `.mcp.json`, `.claude/`, seeds skills) + `Worktrees.detectNodePackageManager`. Merge-back has no Swift-only step: checking the **Main checkout** is clean, `git checkout` the default branch, `git merge --no-ff`, resolving conflicts via `Read`/`Edit`, `swift build && swift test`, `git merge --abort` on failure, `worktree remove` + `git branch -d` on success — every one is a plain `git`/`swift` command. There is no `state.json` mutation and no control-socket round-trip. Wrapping a pure command sequence in an MCP tool would add a wire-format surface for no capability gain.

Crucially, the one existing Swift helper — `Worktrees.mergeAndCleanup` — **refuses on merge conflict** (it throws `WTError` with "resolve manually in the worktree"). The merge agent's entire reason to exist is to *handle* conflicts via **PRD-grounded conflict resolution**, not refuse them. Reusing `mergeAndCleanup` would actively obstruct the agent's core job. A skill that lays out the git/swift command sequence and the abort-and-escalate decision tree lets a Claude agent do the conflict resolution `mergeAndCleanup` cannot.

Keeping it a skill also makes the merge contract inspectable and hot-reloadable as a file under `.claude/skills/orc-merge-worktree/SKILL.md` — the same property every other Foreman/PM protocol has — and keeps the **Local-only merge** and **Clean-main-checkout precondition** rules legible to a human reading the skill rather than buried in Swift.

## Considered alternatives

- **Ship a `merge_worktree` MCP tool symmetric with `create_worktree`.** Rejected. It would either re-expose `Worktrees.mergeAndCleanup` (which refuses on conflict — the case the merge agent must handle) or duplicate the git sequence in Swift. The first defeats the purpose; the second adds a wire-format surface and a Swift/skill drift hazard for a sequence that is already pure `Bash`.
- **Reuse `Worktrees.mergeAndCleanup` directly from the Foreman.** Rejected. It aborts on conflict and exposes no hook for an agent to resolve and continue. It remains correct for the GUI `WorktreeCleanupSheet` path, where conflict → "resolve manually" is the right human-facing behaviour.
- **Have the Foreman itself run the merge inline.** Rejected. The merge is test-bound (minutes of `swift test`) and conflict resolution needs a focused context loaded with one PRD; folding it into the Foreman's loop would bloat the Foreman's context with merge detail and serialize merges against dispatch. A separate short-lived **merge agent** draining a **merge queue** keeps the two concerns apart.

## Consequences

- The merge agent is local-only: it never `git push`es the default branch and never deletes the remote `worktree/*` branch (see **Local-only merge** in `CONTEXT.md`). Auto-merge integrates code; the human still owns the push and the `qa → done` promotion.
- A future reader comparing `create_worktree` (MCP tool) with `/orc-merge-worktree` (skill) and asking "why the asymmetry?" should find their answer here: the discriminator is whether the operation has Swift-only side effects, not whether it touches git.
