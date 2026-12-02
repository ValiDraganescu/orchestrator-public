# Grok agents (Grok Build in Team terminals)

A Team terminal (`SessionKind.claude` = "agent terminal") runs Claude Code or Grok Build: `TerminalSession.engine` (`AgentEngine`, persisted as `PersistedSessionV5.engine`, nil = claude). `agent` (preset), `model`, `effort`, `claudeSessionID` (the engine's own session id) mean the same for both. Verified against grok 1.0.46–1.0.50 end to end in `OrchestratorTest.app` (spawn → hooks → typed channel message → `send_message` reply → `/rename` mirror → restart + resume).

## Launch (`GrokTerminal`, `Session+Grok.swift`)

`env GROK_HOME=<profile> grok --trust --always-approve -s <uuid> | --resume <id> | --resume <src> --fork-session -s <new>  --agent <file> [--model] [--effort] [--rules <prompt-extension.md>]` — the Grok half of the launch chokepoint (`ClaudeTerminal.launchCommand` is the Claude half). Facts it rests on:
- **No `--mcp-config`.** The orchestrator MCP server rides in a per-terminal agent file, `<App Support>/grok-agents/<terminal-uuid>.md`, rewritten every spawn. `mcpServers` must be a YAML **list** (a map fails: "invalid type: map, expected a sequence"). Its `env` is merged into the inherited env (so `orc mcp` keeps `ORCHESTRATOR_SOCKET` / `_SESSION_ID`) and sets `ORCHESTRATOR_AGENT_ENGINE=grok`, which swaps Claude-only wording in `orc mcp`'s instructions.
- **The agent file's body replaces only Grok Build's short agent section** of the system prompt (`<browser_verification>`), not its coding prompt. It carries `GrokTerminal.channelGuidance` + a preset's body (`.claude/agents/<preset>.md`, frontmatter stripped).
- **`--trust`** loads the project's `.claude/settings.local.json` hooks, CLAUDE.md / AGENTS.md and `.claude/skills` with **no startup dialog** — so no matcher chain; the ready signal is the SessionStart hook (`agentDidStart`, 20s fallback).
- **`-s <uuid>`** pins the id of a new session (we mint it, so resume and the rename mirror never wait for a hook). `GrokTerminal.start` picks new / resume (session dir exists under `<home>/sessions/*/<id>`) / fork.

## Hooks

Grok reads Claude's hook file, so one set of hooks serves both engines (`orc session`, `orc agent-state`, `orc agent-stop`; `HookPayload` in `OrchestratorShared` normalizes them): Grok sends Claude's `hook_event_name` / `session_id` / `transcript_path` / `tool_name` but its event fields only in camelCase (`lastAssistantMessage`, `backgroundTasks`, …), sets `GROK_HOOK_EVENT` in the env, and fires an extra `Stop` with `reason: "shutdown"` when it quits (`isQuitStop`, ignored). Narration takes Grok's turn text from the payload (its transcript is not Claude's format).

## Messages to a Grok agent (`TypedInbox`)

Grok has no push channel. `ControlServer.record` (every channel message) queues messages for Grok recipients in `TypedInbox` (`OrchestratorCore/TypedInbox.swift`, also used for a Claude re-hosted without the channel — `docs/architecture/control-plane.md`); they are **typed** into the prompt as `<channel source="orchestrator" from= type= id= [reply_to=]>…</channel>` (bracketed paste + Enter) when the prompt is ready (`agentPromptReady`), the agent is not mid-turn, and the user hasn't typed into that terminal for 4s (`TerminalHostView.lastUserKeystrokeAt`, stamped by the app's keyDown monitor). Retried every 1.5s; flushed on SessionStart and activity changes. The row shows a tray badge (`queuedMessageCount`). Grok replies with the `send_message` MCP tool. `get_messages` still works.

## Rename mirror (`GrokTitlePoller`)

`/rename` lands in the session's `summary.json` as `generated_title` + `title_is_manual: true`; polled every 3s off-main for running Grok sessions. Auto-titles are ignored.

## Profiles (`GrokProfile`, `GrokProfileStore`)

A profile is its own `GROK_HOME` at `~/.grok-profiles/<slug>/` (own `auth.json`, sessions, memory, config; seeded with the master `config.toml`, never auth). Registry `<App Support>/grok-profiles.json`. Login state is read from `auth.json` (email, refresh token) — Grok has no `auth status`. Login = `grok login` in an embedded PTY (`LoginCommandTerminal`). A project's choice (`RootProject.grokProfile`, persisted `PersistedRootV5.grokProfile`): **follow the Claude profile** (default — the Grok profile with the same slug, then name, else `~/.grok`), `master`, or a pinned profile. Grok still reads `~/.claude` compatibility sources from `$HOME` whatever `GROK_HOME` says.

## UI

Agent tabs and the detail header show the engine's brand mark (`OrchestratorUI.AgentEngineLogo`). The Projects "+" menu and the empty checkout screen offer each engine by name; one that isn't installed or logged in for the project (`AgentAvailability`) explains why (`ProjectSpawnActions.spawnAgentIfAvailable`). "From agent…" opens `NewAgentSheet` (engine, name, preset, model, effort, checkout, first prompt) via `AppState.newAgentTarget`. Agent tab menu: **Relaunch on Grok/Claude** (`TerminalStore.relaunch`: fresh conversation, same place/name/preset). Worktree sheet has an engine picker plus model and effort (`AgentLaunchCatalog`: grok-4.7 / -build-fast / 4.6 / 4.5, effort low–xhigh, no xhigh on 4.5; see `Views/Projects/CLAUDE.md`). Settings → Grok Profiles; project menu → Grok Profile ▸. MCP: `new_agent_terminal` takes `engine: claude|grok`; CLI `orc new --grok`.

Not yet: `orc adopt` (IDE-hosted) Grok sessions, `compact_terminal` completion notice for Grok (the `/compact` is typed; the notice relies on Claude's `SessionStart source: compact`).

Tests: `GrokAgentsTests` (launch command incl. a shell round trip of `GROK_HOME`, start logic, agent file, channel block, titles, auth status, profile resolution, hook payloads, additive persistence, inbox gate), `HookMergeTests.testPreRenameBlocksArePrunedOnMerge`.
