# Orchestrator Team Agents — IntelliJ IDEA plugin

Spawns Orchestrator team agents (Claude Code workers) inside IDEA terminal
tabs. The action runs `orc adopt`, which registers the tab as an
**external team member** with the running Orchestrator macOS app — visible
in Orchestrator's Team sidebar, reachable on the channel via
`send_message` / `send_agent_message` — and then boots Claude Code in the
tab, with the exact launch flags an in-app spawn would use.

## Use

- **Tools → New Orc Team Agent…**, the main-toolbar button, or **⌘⌥O**.
- Pick an agent identity (listed from `<project>/.claude/agents/*.md`) or
  "plain claude".
- A terminal tab opens in the project root running
  `orc adopt [--agent <name>]`.

**Tools → New Orc Team Agent in Worktree…** (toolbar button, **⌘⌥⇧O**) does
the same in a fresh git worktree: pick the agent, pick the branch to fork
from (the checked-out branch is listed first), and the Orchestrator app
creates the worktree exactly as its own "New Worktree Claude Code
Terminal…" does (`<project>-worktrees/<slug>-<short>` on a
`worktree/<slug>-<short>` branch, `.mcp.json` + `.claude/` seeded; Node
projects run `<pm> install` first). The tab opens inside the worktree, and
the worker shows in Orchestrator's sidebar as a worktree session with
**Merge & Cleanup Worktree…**. Closing the tab leaves that row in
Orchestrator as a paused session, so the worktree can still be merged or
deleted there (selecting it resumes the conversation in Orchestrator).

The tab is a reworked-terminal tab, so file paths in Claude's output
(`src/foo.ts:19`) are clickable and open in the editor.

Requirements: IntelliJ IDEA 2026.2+, the Orchestrator app is running and the IDEA project's folder
is added to it as a project. Otherwise `orc adopt` prints a clear error in
the tab and exits — nothing is left behind.

Closing the tab kills the worker; Orchestrator notices the process is gone
(15s liveness sweep) and removes its tab. Closing the session from
Orchestrator (its tab's Close) SIGTERMs the process in the IDE tab.

## Build

No Gradle, no SDK download — compiles against the locally installed
IntelliJ IDEA.app with its bundled JBR:

```sh
./build.sh            # auto-detects ~/Applications/IntelliJ IDEA.app
./build.sh "/path/to/IntelliJ IDEA.app"
```

Produces `dist/orchestrator-idea-plugin.zip`.

## Install

IDEA → Settings → Plugins → ⚙ → **Install Plugin from Disk…** → pick the
zip → restart IDEA.
