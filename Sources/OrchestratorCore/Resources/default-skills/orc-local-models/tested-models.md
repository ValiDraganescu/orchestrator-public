# Tested local models

One section per model. A model is here only if someone ran it under Claude Code from Orchestrator and wrote down what they saw. Add a section with the same headings when you test another.

## Qwen4-35B-A3B abliterated (33 GB GGUF)

| | |
|---|---|
| Model file | `Qwen4-35B-A3B-abliterated-Mix-33G.gguf` (33 GB) |
| From | Hugging Face `orcarouter/Qwen4-35B-A3B-abliterated-GGUF` |
| Download | `hf download orcarouter/Qwen4-35B-A3B-abliterated-GGUF Qwen4-35B-A3B-abliterated-Mix-33G.gguf --local-dir <folder>/models/qwen4-abliterated` |
| Server | llama.cpp build b13019, `llama-b13019-bin-macos-arm64.tar.gz` from `github.com/ggml-org/llama.cpp/releases` |
| Machine | MacBook Pro M4 Max, 128 GB |
| Claude Code | 2.1.337 |
| Tested | 5 and 6 December 2026 |

**Server flags** (the model's authors recommend the sampling values; the rest were measured on this machine):

```
-ngl 99 --jinja
--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU
--spec-type draft-mtp --spec-draft-n-max 2
--temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0
```

**Entry in Orchestrator:** window 131072, 2 slots, first port 8088. Also run: window 1,000,000 with 1 slot (the server's `n_ctx_slot` is 1,000,192; llama-server rounds `-c` up to a multiple of 256).

**Speed**

| | |
|---|---|
| Reading input | 820 to 1,100 tokens per second |
| Writing, with the built-in drafting above | 98 to 101 tokens per second on code, 83 on prose |
| Writing, no drafting | 75 tokens per second |
| Four requests at once | 169 tokens per second in total |

**Memory:** the 33 GB file is memory-mapped. A server's own footprint was 7.0 GB with a 131,072 window and one slot, and 7.4 GB with two slots of 131,072 each. With a 1,000,000 window, the server's resident size (`ps`) right after it started was 49 GB with one slot and 76 GB with two; `ps` counts the model file, which every server of the model shares. What a server adds on its own is its footprint (`footprint -p <pid>`): 27 GB for 1,000,000 × 1, so each effort in use at that window (one server each) adds about 27 GB. A 100,000 × 2 server after 13 hours serving an agent: 12 GB (peak 16 GB); a 131,072 × 1 server after 16 hours: 7.3 GB. With two, while a second server (100,000 × 2) ran beside it, the 128 GB Mac had 102.6 GB wired, its 28 GB of swap full and memory pressure at warning (2026-12-07). The KV cache takes about 22.5 KB per token of window: 11 full-attention layers × 2 KV heads × (256 + 256) values × 2 bytes, from the GGUF metadata.

**What was run and seen**

- In an empty folder: created a Python file, ran it and reported the output. 3 turns, 17 seconds.
- Started from Orchestrator's New agent menu: answered a prompt.
- A message from another agent, typed into its prompt: answered with `send_message`. First turn 1 minute 21 seconds with about 63,000 tokens of tools and instructions loaded.
- One server per effort: effort `low` started with `--reasoning-effort low` on its own port and stopped after its last agent closed. Medium and max servers have run side by side (2026-12-07).
- Compaction: on a server whose slot held 100,096 tokens, while Claude Code had been told 1,000,000, the server refused requests past the slot (`request (100142 tokens) exceeds the available context size (100096 tokens)`) and Claude Code compacted after each refusal, at 100,176 and 101,087 tokens, in 47 and 142 seconds (2026-12-07).

**Problems found**

- Tool search makes the server answer 500 ("Unexpected content part type tool_reference"). Orchestrator starts local agents with `ENABLE_TOOL_SEARCH=false`.
- Channels are not available to Claude Code on a local model.
- Claude Code's status line shows a 1M window and its own effort for this model. Neither is true.
- Claude Code does not ask the server for its window. It compacts at `CLAUDE_CODE_AUTO_COMPACT_WINDOW` (at most 1,000,000 for a model it doesn't know); a server with a smaller slot refuses the request first.

**Not tested:** a session that reaches a 1,000,000 window, sub-agents, image input.

**Optional drafter:** `dflash2-Qwen4-35B-A3B-Q8_0.gguf` (431 MB) with `--spec-type draft-dflash2 --spec-draft-model <path> --spec-draft-n-max 4` wrote code at 105 to 108 tokens per second and prose at 72. It is slower than no drafting on prose and with parallel requests. Where the file was downloaded from was not recorded.

## Tried and not used

- **MLX build** (`orcarouter/Qwen4-35B-A3B-abliterated-MLX`, 43 GB) and **Strata build** (`SC117/Qwen4-35B-A3B-abliterated-Strata`): downloaded as experiments. Neither was run under Claude Code, and nothing in Orchestrator starts them.
