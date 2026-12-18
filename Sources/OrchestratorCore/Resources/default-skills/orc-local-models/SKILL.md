---
description: Set up a model that runs on this Mac so Orchestrator can start Claude Code agents on it instead of Anthropic's models. Covers which models were tested, how to install the server and a model, the folder a model lives in (start-server.sh, local-model.json), how to register it with Orchestrator, and how to check it. Use when the user asks to install, add, set up, move or fix a local model or its server, or asks which local models work.
argument-hint: [model or folder]
---

# orc-local-models: models that run on this Mac

Orchestrator can start a Claude Code agent on a model served on this machine. The server is llama.cpp's `llama-server`, which speaks Anthropic's API at `/v1/messages`. Claude Code is pointed at it with environment variables; Orchestrator sets them.

Read [tested-models.md](./tested-models.md) before you pick a model. Do not claim a model works unless it is listed there or you ran the check below.

## How Orchestrator uses a model

- A model is one entry in Orchestrator's list (Settings ▸ Local Models). The entry points at **the model's folder**.
- The folder holds an executable `start-server.sh`. Orchestrator runs it with extra arguments at the end:
  `start-server.sh -c <window × slots> -np <slots> --port <port> [--reasoning-effort <level>]`
- Orchestrator starts one server per effort level, on the first free port from the entry's port upward. It stops a server 60 seconds after the last agent that used it closes.
- A change of window or slots reaches the next agent started or resumed: it gets a new server, and the old one keeps the agents already on it until they close.
- If the folder has no `start-server.sh`, the user must start the server by hand at the entry's address, and there is no effort choice.

So the script has two rules:

1. It must `exec` the server (the process Orchestrator started must be the server itself, or it cannot be stopped).
2. It must pass `"$@"` last. llama-server takes the last value of a repeated flag, so Orchestrator's `-c`, `-np` and `--port` win over the script's own.

## The folder

```
<folder>/
  start-server.sh      required for Orchestrator to start the server
  local-model.json     optional: name, port, window and slots for Settings
  llama.cpp/<build>/   the server
  models/<model>/      the model file
```

Templates are beside this file: [templates/start-server.sh](./templates/start-server.sh) and [templates/local-model.json](./templates/local-model.json). Copy them into the folder and fill in the lines marked `EDIT`.

Put the folder outside any git repository, or add `models/` and `llama.cpp/` to its `.gitignore`. A model file is tens of gigabytes.

## Install

Ask the user where the folder goes before you download anything. Check free disk space first (`df -h <parent>`).

1. **The server.** Take a prebuilt llama.cpp release for this Mac. The tested one:
   ```bash
   mkdir -p <folder>/llama.cpp && cd <folder>/llama.cpp
   curl -L -O https://github.com/ggml-org/llama.cpp/releases/download/b13019/llama-b13019-bin-macos-arm64.tar.gz
   tar -xzf llama-b13019-bin-macos-arm64.tar.gz
   ls   # the server is at <build folder>/llama-server; use that path in start-server.sh
   ```
2. **The model.** Download the file named in [tested-models.md](./tested-models.md) with the Hugging Face CLI (`hf`, from the `huggingface_hub` Python package):
   ```bash
   hf download <repo> <file> --local-dir <folder>/models/<model>
   ```
   A 33 GB download takes a long time. Run it in the background and tell the user.
3. **The script.** Copy `templates/start-server.sh` to `<folder>/start-server.sh`, edit the two paths and the model's flags, then `chmod +x` it.
4. **The manifest.** Copy `templates/local-model.json` to `<folder>/local-model.json` and set the name, port, window and slots.

## Check it before you register it

```bash
<folder>/start-server.sh -c 131072 -np 1 --port 8095 &
until curl -sf -o /dev/null http://127.0.0.1:8095/health; do sleep 1; done
curl -s http://127.0.0.1:8095/v1/messages -H 'content-type: application/json' -d '{
  "model": "x", "max_tokens": 200,
  "messages": [{"role": "user", "content": "Reply with the word READY."}]
}'
kill %1
```

The reply must be JSON with a `content` list. Then check that tool calls work, because Claude Code depends on them: send the same request with a `tools` list and a prompt that needs the tool, and confirm the reply has a `tool_use` block. A model that answers in plain text instead cannot drive Claude Code.

Use a port that is free (`lsof -iTCP:<port> -sTCP:LISTEN`). Do not stop a server you did not start.

## Register it with Orchestrator

Tell the user to open **Settings ▸ Local Models ▸ Add Folder…** and pick the folder. Settings reads `local-model.json` and shows whether it found `start-server.sh`.

You can also edit the list yourself. It is `~/Library/Application Support/Orchestrator/local-models.json` (`OrchestratorLab` for the Lab app), a JSON array:

```json
[
  {
    "name": "qwen4-local",
    "baseURL": "http://127.0.0.1:8088",
    "contextWindow": 131072,
    "slots": 2,
    "folder": "/absolute/path/to/the/folder"
  }
]
```

- `name`: what the Model menu shows. Not `opus`, `sonnet`, `haiku` or `fable`.
- `baseURL`: the address of a server the user starts by hand, and the first port Orchestrator tries for servers it starts.
- `contextWindow`: the tokens one conversation gets. Claude Code accepts nothing under 100,000 for its compaction window, so use 100,000 or more.
- `slots`: conversations one server holds at once. Each gets the whole window, and the server takes the memory for window × slots when it starts. Read the model's Memory line in [tested-models.md](./tested-models.md) before raising either: Qwen4-35B-A3B at 1,000,000 × 2 slots took 76 GB and filled a 128 GB Mac's swap.
- `folder`: absolute path.

The app reads the file again when the New agent menu opens. The model then shows in the Model menu of a new Claude Code agent.

## What a local agent can and cannot do

- **No channels.** Messages from other agents are typed into its prompt. It answers with the `send_message` tool.
- **No Code Mode, no Claude in Chrome, no web search** or other tools hosted by Anthropic.
- **Slow first turn.** Tool search is off (the model's chat template refuses its result), so every tool definition is sent up front. In the Orchestrator project that was about 63,000 tokens and 80 seconds.
- **Effort is set when the server starts**, not per request. That is why Orchestrator runs one server per effort, and each takes the memory for its own window and slots: two efforts in use at once take twice the memory of one.
- **Smaller than Claude.** Good for small, well-described edits. Expect trouble on long multi-step work.
- **Abliterated models have no refusals.** Tell the user to keep a permission mode that asks, not Bypass.

## When it does not work

| What you see | Cause | Fix |
|---|---|---|
| The terminal stays on "Waiting for the local model at …" | The server did not start or is still loading | Read `~/Library/Application Support/Orchestrator/logs/local-model-<port>.log` |
| `couldn't bind HTTP server socket` in that log | The port is taken | Another server holds it; Orchestrator picks free ports itself, so this is a hand-started one |
| `500` with "Unexpected content part type tool_reference" | Tool search is on | The agent was not started by Orchestrator; set `ENABLE_TOOL_SEARCH=false` |
| A warning that `CLAUDE_CODE_AUTO_COMPACT_WINDOW` reads as the 100k minimum | The window is under 100,000 | Raise `contextWindow` |
| `request (N tokens) exceeds the available context size (M tokens)` in the server's log, and Claude Code compacts right after | The server's window is smaller than the one Claude Code was told: a server the user started by hand with a smaller `-c` | Start it with `-c` at least the entry's window, or lower `contextWindow` |
| The agent compacts sooner than the window now in Settings | It started before the window changed | Resume or start it again: it gets a server with the new window |
| No effort menu for the model | The folder has no executable `start-server.sh` | Add it, `chmod +x` |
| Answers stop making sense late in a session | The window is full | `/compact` or `/clear` |

## Adding a model that is not in the list

1. Install it and run the check above, including the tool call.
2. Register it and start an agent on it from Orchestrator. Ask it to create a file, run it and report the output.
3. Send it a message from another agent and confirm it answers with `send_message`.
4. Only then add a row to [tested-models.md](./tested-models.md): the model, where it came from, the server build, the machine, the flags, what you ran and what you saw, and what you did not test.
