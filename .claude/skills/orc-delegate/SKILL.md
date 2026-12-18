---
description: Delegate work to worker Claudes in Orchestrator terminals and run the manager loop — spawn, brief, wait, review, compact, rework, close, and (when the project says so) merge each worker's branch into yours. Use when handing a task to another agent, running agents in parallel, or sending a worker back for another pass on its task.
---

You are the **manager**. A **worker** is a Claude you spawned into its own Orchestrator terminal. The worker knows only what you send it, and it keeps its context between passes. That is why you can send it back to rework a task, and why you compact it before you do.

The tools' own instructions cover addressing, message types and worktree setup. This skill covers the loop.

# Step 0 — Pick the vehicle

- **Orchestrator worker** (`new_agent_terminal`): persistent, visible to the user, can be sent back for another pass. Use it for any task you may iterate on, anything long, anything that edits code.
- **Built-in Agent tool**: one-shot. Its context is gone once it returns, so there is no second pass. Use it for lookups and read-only research you will accept as-is.

Done when every task you hand off has a vehicle.

# Step 1 — Spawn

First read how this project integrates worker branches: `project_settings` returns `worker_integration`.

- **`handoff`** (the default): you report each worker's worktree and branch to the user at Step 6, and merging is their call.
- **`merge-into-manager`**: you merge each accepted worker branch into your own branch, in your own checkout, and the project's gates and pull requests run from there. Before you spawn a worktree worker:
  1. Be on a named branch of your own: not a detached HEAD and not the project's default branch. If you aren't, create one (`git switch -c <name>`, named the way the project names branches), or ask the user when the project's docs don't say how.
  2. Commit your work, so the worker starts from your current files.
  3. Call `create_worktree` with `base` set to your branch. A branch you never pushed comes back as `base_sync: "no_upstream"`, which is fine.

`new_agent_terminal` with a role-shaped `name` (`tests`, `api-migration`) and `parent_is_self: true`. Add `agent` when a `.claude/agents/<name>.md` fits the role. Keep the returned **UUID**: it is the worker's handle, because names get auto-bumped on collision. Workers that edit files alongside you or each other each get their own worktree: `create_worktree`, then pass its path as `cwd`. Keep each worker's `worktree_path` and `branch`.

Done when the worker's `ready` status has reached your channel. End your turn to receive it.

# Step 2 — Brief

One brief carries one task and stands alone:

- **Goal**, and why it matters.
- **Where**: files, directories, the branch, the worktree path.
- **Done-criterion**: something checkable, such as a test passing, a command's output or a behaviour you can observe.
- **Scope**: the files and areas the worker owns.
- **Reply contract**: "Ack with a `status` message first. When finished, send ONE `result` with `reply_to` set to this task's id. Its first line is `STATUS: DONE` or `STATUS: BLOCKED — <reason>`, followed by what changed (files, commits) and how you verified it."
  - With `merge-into-manager`, add: "Commit on your worktree's branch. Do not push, do not open a pull request, and do not switch branches."

Send it with `send_message` (`type: "task"`), or with `send_agent_message` for an agent-file worker. Keep the returned message `id`: results come back tagged with it.

Done when the worker's ack arrives. A brief that lands while the worker is still booting is lost. `delivered_to_subscribers: 0` with `typed_into_prompt: 0` in the response is one sign of that; a missing ack is the other. In either case, send the brief again.

# Step 3 — Wait

End your turn and let the channel wake you. Worker messages arrive as new input. While workers run, do your own share of the work.

Done when every worker's `result` is in.

# Step 4 — Review

A result is a **claim**. Check it against the brief's done-criterion yourself: read the diff (`git -C <worktree> diff <base>...HEAD`, where `<base>` is your branch under `merge-into-manager`) and run the check.

Done when each result has a verdict: accepted, or rework with a concrete gap list.

# Step 5 — Compact, then rework

Every second pass on the same task starts with a compaction. After pass one, the worker's context is full of exploration and tool output. Compacting frees room and brings your feedback into focus. Skip it, and the worker auto-compacts partway through the rework and can lose your feedback in the summary.

1. `compact_terminal` with `id: <worker UUID>` and `instructions: "Keep the task brief, what you changed and why, how you verified it, and open problems. Drop exploration and raw tool output."`
2. End your turn. Wait for the `COMPACTED:` status from the worker's address.
3. Send the rework brief: the gap list, a done-criterion and the same reply contract. Then go back to Step 3.

The same applies to you. Before a long new phase of your own work, `compact_terminal` with no `id` compacts you once your current turn ends.

Done when each rework brief was sent after that worker's `COMPACTED:` arrived.

# Step 6 — Close

## `handoff`

Once a result is accepted, `close_terminal` with the worker's `id`. This also closes its children. For worktree workers, report the worktree path and branch to the user; merging is their call.

Done when every worker you spawned is closed or handed to the user.

## `merge-into-manager`

For each accepted worktree worker, in your own checkout:

1. **Merge** its branch into yours: `git merge --no-ff <worker branch>`. Worktrees share one repository, so nothing is pushed or fetched. Resolve any conflict here, in your checkout, and commit the merge.
2. **Close** the worker: `close_terminal` with its `id`.
3. **Remove** its worktree and branch: `remove_worktree` with `worktree_path`, `delete_branch: true` and `merged_into: <your branch>`. It refuses rather than lose work: `dirty` (the worker left uncommitted changes: have it commit them, or look at them yourself before you discard anything), `not_merged` (step 1 didn't take), `main_checkout` / `not_a_worktree` (wrong path). A `branch_error` in the result means the worktree is gone but git kept the branch: report it rather than force it.
4. **Gate** the merged files: run the project's gates (tests, lint, the full suite, any pre-PR check) in your own checkout. Take the commands from the project's own docs or settings (its `CLAUDE.md`, its profile, its contributing guide); don't guess them. Pull requests are opened from your branch only.

**Parallel workers**: merge them one at a time, and after each merge run the project's fast checks, so a conflict or a break is traced to the worker that brought it. Run the full suite once, after the last merge.

Workers that shared your checkout (no worktree of their own) committed nothing separate to merge: close them once accepted.

Done when each accepted worker branch is merged into your branch, its worktree and branch are gone, and the gates passed in your checkout.
