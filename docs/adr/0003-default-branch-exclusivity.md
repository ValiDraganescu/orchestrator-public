# Default-branch exclusivity and pin

> **Partly superseded (2026-10-05):** the pin is live, but exclusivity is not. `create_worktree` accepts an explicit `base` / `base_from_current_branch`. In-app (the worktree spawn sheet and the cleanup sheet's merge target) the rule still holds; for agent paths the **Project default branch** is only the fallback base.

Every worktree this app creates forks from `RootProject.defaultBranch` and merges back into `RootProject.defaultBranch` — no per-create picker, no per-merge target override. The menu-driven `WorktreeSpawnSheet`'s fork-base picker is removed; `Worktrees.mergeAndCleanup` reads `root.defaultBranch` at merge time rather than `session.worktreeForkedFrom`. As a corollary, while any worktree exists for a project, `defaultBranch` is **pinned** and the Project Settings sheet refuses to change it — allowing the change would silently retarget the merge of every live worktree.

The kanban play-button **Dispatch** already enforced this (see ADR-0002 and the **Dispatch base branch** entry in `CONTEXT.md`); ADR-0003 extends the rule across both create paths and the merge path so it is load-bearing at all four call sites, not just one.

## Considered alternatives

- **Keep `WorktreeSpawnSheet`'s fork-base picker as a power-user override.** Rejected. Two divergent worktree creation paths with different invariants means the rule stops being load-bearing the moment one bypass exists; the merge-target ambiguity reintroduces itself the first time someone forks from "anything else."
- **Merge into `session.worktreeForkedFrom` (historical fork base) instead of current `root.defaultBranch`.** Rejected. The historical value drifts: if `defaultBranch` flipped from `develop` to `main` between worktree creation and cleanup, merging into `develop` re-introduces the fork-base-drift problem the exclusivity rule was designed to eliminate.
- **Warn-and-confirm on `defaultBranch` change while worktrees exist (J2).** Rejected. Allowing the switch silently retargets the merge of every live worktree the moment the user clicks past the warning. Refusal is the only honest behaviour — the user merges-and-cleans-up the worktrees first, then changes the default.

## Why this is hard to reverse

The `defaultBranch` value is the single input to three call sites: `dispatchPMRun` (kanban play-button), `WorktreeSpawnSheet`'s create flow, and `mergeAndCleanup`'s merge target. Re-introducing a per-call picker means re-introducing the divergent-invariant problem at all three sites, AND deciding what to do with the historical `worktreeForkedFrom` field on persisted sessions. The pin further encodes the rule in `RootProject`'s settable config — relaxing the pin means accepting silent merge retargeting.

## Amendment (2026-12-18): agents' worktrees

The rule binds the app's own flows (the spawn sheet, Merge & Cleanup). Agents were already allowed a `base` on `create_worktree`, and a manager under `worker_integration: merge-into-manager` (`docs/architecture/worktrees.md`) forks its workers from its own branch and merges them back into that branch itself, then removes the worktree with `remove_worktree`, which never merges and never reads `defaultBranch`. Those worktrees still pin `defaultBranch` while they exist, and Merge & Cleanup on one still targets `defaultBranch`.
