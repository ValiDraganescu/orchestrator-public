# Kanban-authoritative PRD/task storage across worktree dispatch

> **Obsolete (2026-10-05):** the PRD/kanban pipeline this ADR governs was removed; its successor, the Factory, was removed too (2026-11-05). Kept as history.

> **Superseded by [ADR_0005](0005-mcp-stage-transition-tools.md).** The
> decision below — abs-path skill discipline for PM-side stage moves —
> was overruled after its gambled-on failure mode occurred (PRD_17
> duplicated on disk when a worktree PM stamped its `cwd`-relative
> `.orchestrator/` copy). Stage transitions are now performed by the app
> via the `move_prd` / `move_task` MCP tools; the PM never constructs a
> path. The **Considered alternatives** section below remains accurate
> and is the reason ADR_0005 only re-weighs the *chosen* option, not the
> rejected ones — read it as live analysis. Only the decision is dead.

`.orchestrator/prds/` and `.orchestrator/tasks/` are git-tracked, so a `git worktree add` checks out an independent copy of the kanban storage tree under each worktree. When the kanban play button dispatches a **PM** into a fresh worktree (per PRD_19), the PM's `cwd` is the worktree path, not the project's main checkout — a naive `mv .orchestrator/prds/in-progress/PRD_X.md .orchestrator/prds/qa/` from inside the PM would stamp the worktree's copy, which the kanban (watching the main checkout) would never observe.

We resolve this by making the **main checkout** the single source of truth: the dispatcher passes the PM an absolute path under the main checkout (`/orc-pm implement <main-checkout-abs-path>`), and the seeded `/orc-pm` skill is taught to perform stage stamps against that absolute path, not against `./.orchestrator/...` resolved in its `cwd`. The worktree's own `.orchestrator/` tree is inert — left as-is, cleaned up with the worktree.

## Considered alternatives

- **Symlink `<worktree>/.orchestrator/` to `<mainCheckout>/.orchestrator/`** — rejected. `.orchestrator/` is tracked by git; `git worktree add` checks out the real directory from the base branch, so the symlink would either be clobbered or fight the checkout. Untracking `.orchestrator/` would remove PRD history from the repo, which is a non-starter — putting PRDs in the user's repo is the whole point.
- **PM signals stage transitions via a new control-socket / MCP command; Orchestrator does the `mv`** — rejected. Adds a new wire-format surface and a new failure mode (socket gone / Orchestrator crashed), in exchange for moving "PM knows the right path" from skill discipline to protocol discipline. The skill edit is one sentence; the protocol cost is permanent. Door is left open if PM-side abs-path discipline empirically breaks.
- **Leave `/orc-pm` unmodified and hope the abs-path it receives is enough** — rejected. The seeded skill talks generally about "moving the PRD to qa"; without an explicit instruction, a Claude model may resolve that against its `cwd`. A one-sentence skill edit removes the ambiguity.

## Why this is hard to reverse

The dispatcher's `_dispatch` constructs the slash command against the main checkout's abs-path; the `/orc-pm` skill encodes the abs-path invariant; the kanban's `runPMTargetURL` derivation compares against main-checkout URLs. Switching to per-worktree authoritative storage later means changing all three sites and reconciling the resulting "which copy wins" question across already-spawned worktrees. The abs-path discipline becomes a load-bearing assumption for any future tooling that touches `.orchestrator/` from inside a worktree.
