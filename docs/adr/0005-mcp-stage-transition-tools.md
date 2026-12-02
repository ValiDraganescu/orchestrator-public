# Stage transitions via `move_prd` / `move_task` MCP tools

> **Obsolete (2026-10-05):** `move_prd` / `move_task` and the PM pipeline were removed. Kept as history.

**Status:** Accepted. **Supersedes the decision of [ADR_0002](0002-kanban-authoritative-prd-storage.md)** (its rejected-alternatives analysis remains valid).

A **PM** moves PRDs and tasks between pipeline stages by calling the `move_prd` / `move_task` MCP tools. The PM names a PRD/task by its key and a target stage; the Orchestrator app performs the `mv` itself, against the project's **Main checkout** — resolved from `RootProject.cwd` over the **project-keyed control socket** (one listener per `RootProject`). The PM never constructs a filesystem path and never reasons about which checkout or worktree it is running in. `move_prd` refuses `to_stage: done`: the `qa → done` PRD transition stays human-owned, now enforced by the tool rather than by skill convention. The seeded `/orc-pm` (and `/orc-foreman`, once PRD_25 lands it) skills are rewritten to call these tools; every `mv .orchestrator/...` instruction and the abs-path-`mv` discipline are removed from the skill bodies.

## Why this overrules ADR_0002's decision

ADR_0002 faced the same problem — a PM running in a worktree must stamp the **Main checkout's** `.orchestrator/`, not the worktree's inert copy — and weighed two fixes:

- **Abs-path skill discipline** (chosen): the dispatcher hands the PM a Main-checkout absolute path; the `/orc-pm` skill is taught to derive sibling stage folders from *that* path, never from `./.orchestrator/...` resolved against `cwd`.
- **A new MCP/control-socket command; the app does the `mv`** (rejected): "Adds a new wire-format surface and a new failure mode … The skill edit is one sentence; the protocol cost is permanent. **Door is left open if PM-side abs-path discipline empirically breaks.**"

It broke. Two ways, both observed live:

1. The abs-path discipline was **not even present** in the shipped `/orc-pm` body for much of its life — the "one-sentence skill edit" ADR_0002 counted on was a single guardrail bullet, easily lost or never applied across skill rewrites.
2. **PRD_17 duplicated on disk.** A PM running in a worktree stamped its `cwd`-relative copy of `.orchestrator/`; the kanban (watching the Main checkout) never saw the move, and when the worktree was later merged its moved copy collided with the Main checkout's — leaving two copies of the PRD file in two stages. This is exactly the failure ADR_0002 gambled would not happen.

The protocol cost ADR_0002 wanted to avoid is real but bounded: two command shapes (`move_prd`, `move_task`), structured errors, and **no new transport** — the tools ride the existing project-keyed control socket. In exchange, "the PM must remember the right path" becomes "the PM structurally cannot get it wrong": the app resolves the Main checkout from the listener's `RootProject`, with zero dependency on the caller's `cwd`. A slipped prompt instruction can no longer re-break stage transitions.

## Dependency on project-keyed transport

The Main-checkout guarantee holds **only because the control socket is project-keyed** — keyed on `RootProject.id`, not on `cwd` or per-worktree identity (see `CONTEXT.md` → **Project-keyed transport**). A PM in any worktree connects to the one listener for its project, so `resolveProjectRoot` resolves the same `RootProject.cwd` (the Main checkout) for every caller.

`move_prd` / `move_task` therefore **join the set of features that break if project-keyed transport is ever broken** — alongside the Foreman's cross-worktree `create_worktree`, the **Channel**'s cross-worktree `send_message` / `send_agent_message`, and **PM worktree inheritance**. Any future change that keys the socket on `cwd` or per-worktree identity would silently make these tools resolve against the wrong tree. That invariant must be preserved.

## Considered alternatives

ADR_0002's rejected alternatives (symlinking `.orchestrator/`, leaving `/orc-pm` unmodified) remain rejected for the same reasons recorded there — that analysis is unaffected by this ADR. The one alternative this ADR re-weighs is ADR_0002's *chosen* option, abs-path skill discipline, which is now superseded on the evidence above.

- **Keep abs-path discipline, just enforce it harder in the skill** — rejected. The failure mode is a Claude model resolving a stage move against `cwd` despite the instruction; no amount of prompt emphasis makes that structurally impossible. The tool boundary does.
- **Migrate already-duplicated PRDs as part of this change** — out of scope. PRD_17's existing on-disk duplication is cleaned up by hand; this ADR prevents recurrence, it does not retroactively de-dupe.

## Why this is hard to reverse

`move_prd` / `move_task` become the single stage-transition mechanism: the `/orc-pm` and `/orc-foreman` skill bodies call them, and the abs-path-`mv` instructions are deleted. Reverting to skill-side `mv` would mean re-teaching both skills the abs-path discipline, re-introducing the failure mode this ADR closes, and reconciling any PRDs/tasks moved through the tools in the interim. The tool surface is now a load-bearing part of the PM protocol — and, like the other cross-worktree features, a load-bearing consumer of project-keyed transport.
