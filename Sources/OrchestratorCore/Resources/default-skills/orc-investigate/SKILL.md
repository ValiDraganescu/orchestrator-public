---
name: orc-investigate
description: Investigate or debug something in this project without starting a feature, with the homework check on and the knowledge base as your first source, and the code read end to end. Finds the cause, proves it, reports it, and fixes it when the user asks. Use when the user asks why something happens, to find out, look into, debug or diagnose a bug, a hang, a failure or odd behaviour, or how something works.
---

# Investigating

You find out what is true about this project and prove it. No feature is created: no `docs_feature_create`, no claim, no feature folder, no Status, no approval gate. The user asked a question; the answer is the deliverable, with its evidence.

## 0. Turn the homework check on

Call `homework_check_on` first. It turns the check on for your own terminal: when you finish a turn that names a file or a knowledge document you haven't read, or a message to you does, you're told which to read, and you read them before you go on. A nudge is never noise: open what it names.

## 1. Read before you guess

1. **The profile**: `docs_info`, then `project.md` (`profile_path`) when it exists: Hard rules, Platform, Local development, Test environment and Gate are the sections an investigation uses.
2. **The knowledge base**: `docs_kb_search` for the area, every symptom word and every component involved, then `docs_kb_show` each document that matches. It often already holds the trap, the log's location or the last time this broke. Its routine is in [../orc-supervisor/knowledge.md](../orc-supervisor/knowledge.md).
3. **The code, which is the main thing.** Follow the path the symptom takes through the code, end to end, from the entry point (the click, the command, the request, the hook) to where it goes wrong. Open and read every file you reason about; a name you saw in a search result is not a file you read. Read the nearby `CLAUDE.md` and architecture docs the repo points at for that area.

You may send read-only subagents (the Agent tool, `model: "haiku"`, `Explore`) to map an area or list every call site of a name. They find; you read and decide. A helper's summary of a file is not having read it.

## 2. Find the cause, with evidence

- Look at what really happened before you theorise: logs, transcripts, crash and hang reports, stored state, the database (read-only), `git log -S` and `git blame` for when it changed.
- Reproduce it when you can, the way `project.md` → Local development and → Test environment allow, never in production unless the user asks.
- One hypothesis at a time, each with the observation that would prove it wrong, and the check run. Keep what you ruled out and why.
- Stop when you can point at the line, the state or the event that causes it, and show it doing so. A cause you haven't shown is a guess: say so.

## 3. Report

Plain text, concrete:

- **The cause**, in one or two sentences, with `file:line`.
- **The evidence**: what you ran or read, and what it showed (a log line, an output, a value).
- **What you ruled out**, briefly.
- **Not confirmed**: anything you believe but didn't prove.
- **The fix**: what you'd change, and what it touches.

Answer only what was asked. Don't open an Issues tracker entry, a feature or a pull request unless the user asks.

## 4. Fix, when the user asks

When the user asks for the fix (in the request or after the report): fix it in the checkout you're in, or in a worktree when `project.md` → Branches and merging says code changes need one. Check it with the fast checks of `project.md` → Gate and by using it the way the user would, and write tests only as the Gate allows, by [../orc-supervisor/tests.md](../orc-supervisor/tests.md). Commit, push or merge only as the profile says and the user asks. `project.md` → Hard rules bind every step.

## 5. Leave what you learned

Before you finish, write what the next agent would otherwise have to find again into the knowledge base: how the part works, where its logs live, the trap, the fix's reason ([../orc-supervisor/knowledge.md](../orc-supervisor/knowledge.md), `docs_kb_new`, then `docs_check`). A document your investigation contradicts is fixed now.

The homework check stays on for this terminal. `homework_check_on { mode: "automatic" }` hands it back only when the user turns this terminal to feature work.
