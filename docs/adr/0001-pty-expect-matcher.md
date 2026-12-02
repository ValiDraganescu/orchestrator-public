# Reactive PTY output matching via `expect`, not absolute timers

Orchestrator's Claude startup chain (dismiss trust-folder dialog → dismiss dev-channels dialog → autotype slash commands from PRD_16's dispatcher) used absolute-time `DispatchWorkItem`s — `+200ms` shell-claude, `+3000ms` blind `\r`. A spike against a real `claude` spawn (see `.orchestrator/spikes/20260518-claude-startup-bytes/`) showed the single `\r` at +3s only dismisses the first of two dialogs in the first-spawn-per-cwd case; the dev-channels dialog blocks indefinitely thereafter. The whole chain is timer-fragile.

We replace it with a reactive primitive: `TerminalHostView.expect(text:then:)` registers an `Expectation` against an ANSI-stripped substring of PTY output; the handler returns `.continue` (stay armed, resume scan past the match) or `.done` (auto-cancel). Multiple matchers can be armed simultaneously (list, not single-slot), each with its own registration offset so it only sees output that arrived after registration (fresh-only scan, no buffer backfill). Handlers run on the main queue. A 1 MB rolling ANSI-stripped buffer per view is allocated always but only written-to / scanned when at least one matcher is armed (the "gate"); idle terminals pay zero CPU.

The Claude-specific needle strings (`"Yes, I trust this folder"`, `"WARNING: Loading development channels"`, `"bypass permissions on"`) live as `public static let` on `ClaudeTerminal` in `Session.swift` with doc-comment maintenance contracts (what it matches, when it appears, symptom on break). A 15s global fallback timer fires the user-supplied ready callback even if the TUI-ready needle never matches, so the chain degrades to "noticeable pause" rather than "silent stuck."

## Why this is hard to reverse

The 1 MB-with-gate sizing and the always-on-when-armed scan loop become per-session memory and CPU baselines the codebase assumes. Switching to "always-on stripping" later means deciding what to do with long-lived sessions that have been running without a buffer; switching to a smaller buffer means revisiting wraparound semantics. The fresh-only-scan choice means matchers cannot retroactively bind to history — adding "scan-on-register" later is an API addition, not a swap.

## Considered alternatives

- **Single matcher slot with chain-in-handler** — rejected for the startup chain. The "trust dialog absent when already trusted" case forced a skip-forward fallback in every step; list-of-matchers handles it naturally.
- **8 KB rolling buffer** — rejected. 1 MB is still trivial per-session (10 MB for 10 active sessions) and removes wraparound edge cases from the hot path.
- **Match raw bytes (not ANSI-stripped)** — rejected. Every needle the spike found was clean text; raw-byte matching would force callers into regex. Door is left open for a future `expect(bytes:)` if a control-sequence use case appears.
- **Per-matcher fallback timers** — rejected. The trust matcher is allowed to never fire (skipped-when-trusted); per-matcher timeouts would log false alarms constantly. One global timer keyed to TUI-ready is enough.
- **Hot conditional ANSI strip (always strip when running, ignore the gate)** — rejected. A long-lived Claude session with no matchers armed would burn CPU stripping output nobody reads.
