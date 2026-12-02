# Orchestrator core

A Mac app where each project holds a tree of terminal sessions, many of them running Claude, and where those Claudes coordinate through a project-scoped channel. Around that core: pull request review, a personal assistant with voice and reminders, and notes.

## Language

### Projects and sessions

**Project**:
A directory the user opened in Orchestrator. It is the unit of scope for sessions, the channel, subagents, skills and the Claude profile. In code it is a `RootProject`, and in older code a "root".
_Avoid_: workspace, repo (a project need not be a git repo), project session.

**Main checkout**:
The project's own directory, as opposed to any of its **Worktrees**. Merges land here.
_Avoid_: main repo, primary checkout.

**Session**:
One terminal in a project's tree. Its **Session kind** is a plain shell, a Claude agent, or a hidden **Run**. A session is *running* (live process) or *paused* (remembered, with no process until selected).
_Avoid_: terminal when meaning the model (fine for the on-screen panel), tab.

**External session**:
A Claude that Orchestrator did not start (an IDE terminal tab, say) and that joined a project with `orc adopt`. It belongs to the team, but Orchestrator owns no terminal for it.
_Avoid_: remote session, IDE session.

**Run** / **Run config**:
A saved command (dev server, build) and the hidden session that executes it.

**Worktree**:
A sibling git checkout on its own branch where an agent works without touching the **Main checkout**. It ends by being merged back, or deleted without merging.

**Project default branch**:
The branch a project's worktrees fork from and merge into unless a caller names another base. It is Orchestrator's setting, which is distinct from the remote's default and from the currently checked-out branch.
_Avoid_: default branch (ambiguous with GitHub's), main branch.

**Claude profile**:
A separate Claude Code identity: its own login, memory and transcripts. Each project runs every one of its Claudes on one profile, or on the default identity.
_Avoid_: account (a profile holds an account but also memory and settings), config dir.

### Agents and coordination

**Channel**:
The project-scoped message bus between sessions. Any session in the project can address any other, whichever worktree either one lives in.
_Avoid_: inbox (the per-session end of the channel), chat.

**Subagent**:
A named agent definition in the project's `.claude/agents/`. It is both a Claude Code subagent and the template a task message is rendered from.
_Avoid_: template, persona.

**Skill**:
A named, user-editable prompt in the project's `.claude/skills/`, invoked as `/<name>`. Orchestrator seeds a default set and never overwrites edits.
_Avoid_: slash command (same surface, older name), MCP prompt.

**Prompt extension**:
Project text appended to the system prompt of every Claude the project spawns.

### Personal assistant

**Assistant**:
The single persistent Claude that is the user's personal assistant. It lives in its own home directory, belongs to no project, and is reached through the Assistant tab or by voice.

**Dictation**:
Speech captured system-wide, turned into cleaned-up text and delivered to wherever the user is typing.
_Avoid_: transcription (one step of dictation), voice input.

**Dictation vocabulary**:
The user's `heard => meant` corrections applied to every transcript: a global list, plus a per-project list that wins on conflict.

**Reminder** / **Alert**:
A reminder is the user's dated, optionally recurring request to be told something. Each occurrence × lead time becomes one alert, which rings as a phone alarm and on the Mac.
_Avoid_: alarm when meaning the reminder (the alarm is how an alert is delivered), Apple Reminders (not used).

**Note**:
A voice-dictated Markdown document with screenshots, captured by speaking commands such as "screenshot 2".

**Monitor number**:
The user's stable number for a physical display, used by spoken screenshot commands in notes and dictation.

### Terminal mechanics

**Expectation**:
A one-shot matcher that fires the first time given text appears in a session's terminal output. The Claude start-up dialogs are dismissed through a chain of expectations.
_Avoid_: needle, await, watch.

**Project treemap**:
A view of a project as nested rectangles, one per folder and file, with each file's area proportional to its **Line count**. Clicking a file opens it in the IDE.
_Avoid_: package explorer, bundle analyzer, dependency graph.

**Line count**:
The raw newline count of a text file. Binary files count as zero.
_Avoid_: LOC when meaning non-blank lines.

**Treemap exclusion list**:
Gitignore-style patterns that remove paths from the treemap: an app-wide list plus a per-project list.
_Avoid_: ignore file (it does not affect git).

### Projects sidebar

**Project sort mode**:
How the Projects list is ordered: by **Usage** (switch count, then recency), by **Date added**, or **Manual** (dragged). Only Manual stores the order. The other two are projections, so dragging does nothing in them.
_Avoid_: alphabetical (deliberately dropped).

**Project activity indicator**:
The dot on a project row meaning "something in this project is running". It does not distinguish a shell from an agent.

## Relationships

- A **Project** has one **Main checkout**, zero or more **Worktrees**, a tree of **Sessions**, one **Channel** and at most one **Claude profile**.
- A **Reminder** expands into many **Alerts**. The **Assistant** creates reminders, but reminders do not belong to a project.

## Flagged ambiguities

- "worker" means any Claude a manager spawned through the `orc-delegate` skill.
- "root" in code is the **Project**. Use "project" in prose.
- **Project default branch** vs the fork base: worktrees made in the app fork from and merge into the default branch, but agent-created worktrees (`create_worktree`) may fork from an explicit base (the current branch). So the default branch is binding for the human path and only a fallback for agents. ADR 0003 has the status note.
