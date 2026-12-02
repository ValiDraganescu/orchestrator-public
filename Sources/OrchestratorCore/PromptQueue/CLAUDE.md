# Up next (prompt queue)

Prompts lined up for an agent terminal (Claude Code or Grok Build) without typing them into it mid-turn. One item goes out per finished turn, so the agent finishes its current work before it reads the next ask.

## Model

- `TerminalSession.promptQueue: [QueuedPrompt]` and `promptQueuePaused`, persisted on `PersistedSessionV5` (`promptQueue`, `promptQueuePaused`, additive optionals, nil = empty / not paused). They survive a relaunch.
- Runtime only: `promptQueueSendAt` (the countdown's deadline), `promptQueueHold` (why the head waits, shown in the panel), `promptQueuePanelOpen` / `promptQueueFocusToken` (UI).

## When the head goes out (`PromptQueueRules.hold`, `PromptQueueDispatcher`)

The trigger is the **Stop hook itself** (`applyAgentState`, after `TypedInbox.flush`), not "the activity is `.finished`".

| Turn end | Result |
|---|---|
| Stop → `.finished` | 10s countdown (`PromptQueueRules.countdown`), rules checked again, then the head is typed |
| Stop → `.needsInput` (question, plan, permission, `StopFailure`) | hold `askedSomething` until the next turn end |
| Stop → `.background` (tests / build / subagent pending) | hold `backgroundWork`; Claude's next Stop decides |
| `idle_prompt` turning `.working` into `.finished` (Esc: no Stop) | hold `interrupted` |
| A keystroke in that terminal after the turn started (`TerminalHostView.lastUserKeystrokeAt` > the UserPromptSubmit time; unknown start: within `TypedInbox.userTypingGrace`) | hold `userTyped`: a draft may be at the prompt, or a message queued in Claude Code itself |
| `SessionStart source=compact` (`set_agent_session`) | counts as a turn end (compaction fires no Stop) |
| The agent's prompt is ready after a spawn or resume (`.ready`: Claude's TUI-ready matcher, Grok's SessionStart; armed in `wireAndResume` by `armPromptQueueOnReady`, after any first prompt) | counts as a turn end: a fresh agent ends no turn until someone prompts it. A `.none` agent counts as idle only on this and on compaction |
| Paused / not running | hold `paused` / `notRunning` |
| Cancel on the countdown | hold `cancelled` until the next turn end |

- Checked in the Lab on 2026-11-18: a prompt queued straight after `new_agent_terminal`, one queued while the agent boots, and one queued after a finished turn each wait in the panel, then go out 10 s after the agent's prompt is ready or its turn ends.
- Adding the first item to an agent sitting `.finished`, or `.none` and ready since its start, starts the countdown right away. A fresh agent's queue once waited for a Stop that never came (found in the Lab, 2026-11-18).
- Sending: bracketed paste + Enter (`feedInput`), or key by key + Return for a one-line `/command` (`ClaudeCompaction.type`; a pasted slash command is just text). It then sets `activity = .working` (like `TypedInbox`) so nothing types into the turn it started. Grok also needs `agentPromptReady`.
- **Send now** (panel, row, `sendNow`) types regardless of the agent's state: the user asked.
- Channel messages typed by `TypedInbox` go first: they make the agent busy, so the queue waits for that turn.

## Surfaces

- **Panel** (`Views/Projects/PromptQueue/PromptQueuePanel`) under every in-app agent terminal (`TerminalDetail`): the header (count, countdown + Cancel, the hold reason, pause, Send next) always shows; the list (double-click edits, hover: up / down / edit / send / remove, drag a row onto another, right-click menu) and the input open under it. The input (`PromptInputView`, TextKit 1 `NSTextView`): Return is a newline, ⌘↩ adds, ⇧⌘↩ adds first, Esc closes the panel.
- **View ▸ Up Next (⌥⌘U)** opens the selected agent's panel with the caret in the input; again (from the input) closes it.
- **Agent tab** shows a count badge (dimmed while paused).
- **MCP `queue_prompt`** (`id` = UUID / title / `name:<8hex>`, default the caller; `text`; `position` `end` | `front`; no `text` lists) and **`orc queue [--to ID] [--front] [TEXT | -]`**, both the control command `queue_prompt` (`ControlServer+PromptQueue.swift`). Refused for plain shells and `orc adopt` sessions (no PTY of ours). Any other argument is refused with an error, in the MCP tool and in the control command (`queuePromptArguments`): a prompt sent as `prompt` was once read as "no `text`", so the call listed the queue, returned success with `queue: []`, and the user's words were gone (Lab, 2026-11-18). A call that added something always carries `added_id`.

No automated tests (root `CLAUDE.md` → Rules): check a change in Orchestrator Lab. The old `PromptQueueTests` / `QueuePromptCommandTests` are no longer run.
