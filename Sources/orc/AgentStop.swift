import Darwin
import Foundation
import OrchestratorShared

/// Entry point for `orc agent-stop <terminal-uuid>`. Invoked by the Stop
/// hook (Claude Code's or Grok Build's) at every assistant-turn boundary.
///
/// Contract (PRD US-002):
/// • Caller already filtered empty UUID via the main.swift early-exit — we
///   assume the first arg is a non-empty UUID string.
/// • stdin carries the Stop-hook JSON payload. Claude's must include
///   `transcript_path`; we read the last assistant message from that JSONL.
///   Grok's carries the turn's text itself (`lastAssistantMessage`) and its
///   transcript is not Claude's format, so Grok skips the transcript read.
/// • Before spending any cycles on summarisation, we ask Orchestrator for the
///   terminal's current `narrationMode`. `off` → exit 0 (FR-5, zero API cost
///   when off). `endOfTurn` on a mid-turn message → exit 0.
/// • Summarising uses `claude -p --model sonnet --output-format text` with
///   `ORCHESTRATOR_SESSION_ID` scrubbed from the child env. Scrubbing the
///   env var is LOAD-BEARING: our Stop hook expands it inline, and
///   `main.swift` early-exits on empty, so the summariser's own Stop hook
///   resolves to `orc agent-stop ""` → silent exit → no recursion. We
///   cannot use `--bare` (the prior approach) because it skips keychain
///   reads, breaking OAuth-subscription auth. 30s hard timeout.
/// • On every failure path we log to `~/Library/Application Support/
///   Orchestrator/logs/orc-agent-stop.log` and exit 0. Narration is
///   additive; we never want to block Claude Code's next turn or surface an
///   error to the user.
func runAgentStop(_ rest: [String]) {
    let hookStart = Date()
    let firstArg = rest.first ?? ""
    guard let terminalID = UUID(uuidString: firstArg) else {
        agentStopLog("agent-stop: first arg '\(firstArg)' is not a UUID; exiting")
        return
    }

    let stdinData = FileHandle.standardInput.readDataToEndOfFile()
    guard !stdinData.isEmpty, let payload = HookPayload(data: stdinData) else {
        agentStopLog("agent-stop: could not parse stdin JSON (bytes=\(stdinData.count)); exiting")
        return
    }
    if payload.isQuitStop { return }

    // The turn's text: the payload's `last_assistant_message` when the
    // engine sends it (no wait), else the transcript, polled until its
    // newest assistant entry is fresh (`StopTurnReader`).
    guard let reading = StopTurnReader.read(payload: payload, hookStart: hookStart) else {
        agentStopLog("agent-stop: could not find a usable assistant turn; exiting")
        return
    }
    let assistantText = reading.turn.text, isMidTurn = reading.turn.isMidTurn
    if reading.gaveUp {
        agentStopLog("agent-stop: gave up waiting for fresh entry after \(StopTurnReader.maxReads) reads; using possibly-stale ts=\(reading.turn.timestamp.map(String.init(describing:)) ?? "nil") vs hookStart=\(hookStart)")
    } else if reading.retries > 0 {
        agentStopLog("agent-stop: retried \(reading.retries) time(s) waiting for fresh assistant entry")
    }
    agentStopLog("agent-stop: turn from \(reading.source.rawValue) in \(Int(Date().timeIntervalSince(hookStart) * 1000)) ms")

    let trimmed = assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        // Empty / whitespace-only assistant text: skip entirely (PRD AC).
        return
    }
    agentStopLog("agent-stop: assistant-text midTurn=\(isMidTurn) chars=\(trimmed.count) input=\(preview(trimmed))")

    // Control socket: on empty $ORCHESTRATOR_SOCKET we exit quiet — same
    // posture as the rest of the Stop-hook path.
    guard let socketPath = OrcEnv.socketPath else {
        agentStopLog("agent-stop: ORCHESTRATOR_SOCKET unset; exiting")
        return
    }
    let client: Client
    do {
        client = try Client(socketPath: socketPath)
    } catch {
        agentStopLog("agent-stop: cannot connect to \(socketPath): \(error); exiting")
        return
    }

    // Mode gate. Unknown session → off (matches the control-server's
    // fail-closed behaviour). `endOfTurn` + mid-turn message → skip.
    // Piggybacks the summariser config (GUI is the source of truth; orc
    // has a separate UserDefaults domain and can't read it directly).
    let modeResp = fetchNarrationMode(client: client, sessionID: terminalID)
    switch modeResp.mode {
    case "off":
        return
    case "endOfTurn":
        if isMidTurn { return }
    case "everyStop":
        break
    default:
        // Unknown value: treat as off.
        return
    }

    // Short-message bypass: for concise assistant turns, the raw text is
    // pleasant to listen to verbatim and the ~2s Haiku summariser round-trip
    // is pure overhead. Threshold measured in the *stripped* length so
    // markdown-heavy short messages still qualify. Both the enable-flag
    // and the threshold come from the GUI's UserDefaults via modeResp.
    //
    // Pre-scrub BEFORE both paths: strip commit hashes, rewrite noisy
    // filenames like `task_IImROtjQMF63-restaurants-update.test.ts` into
    // `restaurants update test`, strip URLs. The short-bypass has no LLM
    // to re-rewrite these, and pre-scrubbing the summariser input means
    // Haiku never sees the raw noise and cannot regress to reading it aloud.
    let stripped = scrubForSpeech(stripMarkdownForSpeech(trimmed))
    let cleaned: String
    if !modeResp.summariseEnabled || stripped.count <= modeResp.summaryThreshold {
        cleaned = stripped
        let reason = modeResp.summariseEnabled ? "short-bypass" : "summariser-disabled"
        agentStopLog("agent-stop: \(reason) chars=\(stripped.count) threshold=\(modeResp.summaryThreshold) output=\(preview(stripped))")
    } else {
        // Long message: summarise. 30s ceiling. Feed the already-scrubbed
        // text so the summariser can't leak hashes/paths even if its prompt
        // rules misfire.
        let scrubbedInput = scrubForSpeech(trimmed)
        guard let summary = summariseViaClaude(assistantText: scrubbedInput) else {
            // Timeout / exec failure already logged inside the helper.
            return
        }
        let summarised = scrubForSpeech(sanitiseSummary(summary))
        if summarised.isEmpty {
            agentStopLog("agent-stop: summariser returned empty; skipping narrate")
            return
        }
        if summarised.lowercased() == "none" {
            agentStopLog("agent-stop: summariser returned 'none' (trivial message); skipping narrate")
            return
        }
        cleaned = summarised
        agentStopLog("agent-stop: summary chars=\(summarised.count) output=\(preview(summarised))")
    }

    // Fire-and-forget narrate call. Failure logs and returns.
    do {
        let resp = try client.request(Request(cmd: "narrate", args: [
            "session_id": AnyCodable(terminalID.uuidString),
            "text": AnyCodable(cleaned),
        ]))
        if !resp.ok {
            agentStopLog("agent-stop: narrate failed: \(resp.error ?? "unknown")")
        }
    } catch {
        agentStopLog("agent-stop: narrate request failed: \(error)")
    }
}

/// Response shape for the `get_narration_mode` round-trip.
private struct NarrationConfig {
    let mode: String
    let summariseEnabled: Bool
    let summaryThreshold: Int
}

/// Round-trip `get_narration_mode` against the control socket. On any failure
/// the response reads as `.off` so the caller skips narration silently. The
/// summariser defaults (enabled, 200) mirror the historical hard-coded
/// behaviour — they're only consumed when the GUI-authored config isn't
/// present, which in practice never happens since they're returned on every
/// mode query.
private func fetchNarrationMode(client: Client, sessionID: UUID) -> NarrationConfig {
    let fallback = NarrationConfig(mode: "off", summariseEnabled: true, summaryThreshold: 200)
    do {
        let resp = try client.request(Request(cmd: "get_narration_mode", args: [
            "session_id": AnyCodable(sessionID.uuidString),
        ]))
        guard resp.ok, let dict = resp.result?.value as? [String: Any] else {
            return fallback
        }
        let mode = (dict["mode"] as? String) ?? "off"
        let summarise = (dict["summarise_enabled"] as? Bool) ?? true
        let threshold = (dict["summary_threshold"] as? Int) ?? 200
        return NarrationConfig(mode: mode, summariseEnabled: summarise, summaryThreshold: threshold)
    } catch {
        agentStopLog("agent-stop: get_narration_mode failed: \(error)")
        return fallback
    }
}

/// Exec `claude -p --model sonnet --output-format text "<prompt>"` with
/// `ORCHESTRATOR_SESSION_ID` stripped from the child environment.
/// Returns trimmed stdout on success; nil on non-zero exit, missing binary,
/// or 30s timeout. Sonnet is preferred over Haiku here because the prompt
/// does non-trivial surgery (first-person rewrite, verbatim question
/// preservation, SQL / commit / path substitutions, enumerated-item
/// expansion) and Haiku was noticeably sloppier on the instruction-
/// following. The latency tax is ~1-2s extra per narration vs. Haiku.
///
/// We deliberately do NOT pass `--bare` here: `--bare` blocks keychain reads,
/// which breaks the common OAuth-subscription auth path (no `ANTHROPIC_API_KEY`
/// in env, token lives in the Keychain). `claude --help` confirms there is no
/// flag that disables hooks without also disabling keychain.
///
/// Recursion prevention (replacing `--bare`'s hook-skip): we scrub
/// `ORCHESTRATOR_SESSION_ID` from the child env. Our Stop hook expands
/// `$ORCHESTRATOR_SESSION_ID` inline (see `.claude/settings.local.json`) and
/// `main.swift` early-exits when `orc agent-stop` is called with an empty
/// first arg. So the summariser's own Stop hook resolves to `orc agent-stop ""`
/// → silent exit → no recursion.
private func summariseViaClaude(assistantText: String) -> String? {
    // Hard prompt. Haiku kept leaking preamble ("Here's your summary:",
    // "Got it. Here are my answers...") with the old vague phrasing. This
    // version: (1) gives one imperative with no room for interpretation,
    // (2) explicitly bans quotes / preface / formatting, (3) delimits the
    // input so Haiku treats it as data not instructions, (4) demands the
    // raw sentence only as output, (5) speaks in first person so the
    // spoken narration sounds like the assistant itself, (6) preserves
    // any user-facing questions verbatim — paraphrasing questions defeats
    // the whole point of hearing a summary when work needs your input.
    let prompt = """
    You rewrite an assistant's reply into speech for a text-to-speech engine. The user will HEAR your output — they cannot see it.

    Write in the first person, as if you are the assistant talking to the user. Use "I" — never "the assistant", never third person.

    Output format:
    1. First line: ONE short first-person sentence summarising the message as a whole.
    2. If the message enumerates multiple distinct items — named changes, features, bullets, numbered points, rules, steps, findings, table rows, observations — add ONE line per item with a brief first-person description. Enough that the user knows WHAT each item is, not just that there were N of them. Keep any short label the message used (e.g. "(a)", "1.", or a bold title).
    3. For EACH question the message asks the user (questions that request a decision, confirmation, choice, or information), append the question on its own new line, copied WORD-FOR-WORD from the original message. Do not paraphrase, shorten, rephrase, or combine. If the original says "Should we use 200 or 300?", you output "Should we use 200 or 300?" — exactly those characters. ALL such questions must appear — do not drop any.
    4. Ignore rhetorical questions, hypothetical "what if" musings, and questions the assistant is asking itself.

    CRITICAL — condense, do not truncate:
    - Long messages must be compressed across the WHOLE content, not cut off after the first few items. If the input names 8 tables, your output names all 8 (one tight line each). If the input has 5 findings, your output has 5 findings.
    - Tighten per-item prose aggressively — one short clause is plenty. Prefer "flat bookings keeping pace" over "flat bookings is tracking source changes normally with zero drift".
    - Drop prose that only exists to connect items (transitions, restatements, "as noted above"). Keep the facts.
    - Drop tables, ASCII art, and raw numeric dumps — reduce to the trend they illustrate. A table comparing 6 rows becomes one line per row stating just the row name + the change.
    - Never end with "…" or "and more" or "several others". Name every distinct thing the message names.

    Content rules — speech-friendly substitutions:
    - NEVER read out file paths. Mention only the filename. "/Users/vali/git/dev/orchestrator/Sources/orc/ClaudeStop.swift" becomes "ClaudeStop.swift".
    - NEVER read out commit hashes, SHA fragments, or UUIDs. If a commit is mentioned, say "a commit" or describe what changed instead. "committed 36d1296" becomes "I committed the changes".
    - NEVER read out URLs. Say "a link" or the human-readable name if one is obvious.
    - NEVER read out SQL queries verbatim. Replace each SQL statement with a plain-English description of what it does. "SELECT id, email FROM users WHERE created_at > '2025-01-01'" becomes "a query that reads the id and email of users created after January 2025". "UPDATE orders SET status='shipped' WHERE id=42" becomes "an update that marks order 42 as shipped". "DROP TABLE foo" becomes "a statement that drops the foo table".
    - IGNORE tool calls and tool results entirely. Do not mention that tools were called, do not name the tools ("Read", "Bash", "Grep", "Edit"), do not summarise tool outputs. Treat tool-call blocks and their results as invisible — focus only on the assistant's natural-language prose. If the message is ONLY tool calls with no prose, output "none".
    - Strip other unspoken noise: line-number refs ("file.swift:42" → "file.swift"), hex addresses, long identifiers.

    Formatting rules:
    - No preamble ("Here's…", "Got it.", "Based on…", "Summary:").
    - No surrounding quotes, no markdown, no bullets, no code formatting.
    - No trailing commentary after the last question.
    - If the message is empty or trivial and asks no questions, output the single word: none

    Example — summary + two questions:
    Input: "Good catch — the prompt mandates third person. Two calls: what threshold counts as short (200 chars)? And should markdown stripping be more aggressive on tables?"
    Output:
    I want to relax the prompt and have two design calls for you.
    what threshold counts as short (200 chars)?
    And should markdown stripping be more aggressive on tables?

    Example — summary + multiple options + question:
    Input: "I see two ways forward. **(a) Ship the bugfix alone** — small, reviewable, low risk but leaves the root cause alive. **(b) Refactor the whole handler** — larger PR, addresses the underlying race, but slower. Which do you want?"
    Output:
    I see two ways forward on the bugfix.
    (a) ship the bugfix alone — small and low-risk, but leaves the root cause alive
    (b) refactor the whole handler — larger PR, fixes the race, but slower
    Which do you want?

    Example — commits and file paths:
    Input: "Committed as 36d1296 — 38 files changed. Key edits in /Users/vali/git/dev/orchestrator/Sources/Orchestrator/Narrator.swift and /Users/vali/git/dev/orchestrator/Sources/orc/ClaudeStop.swift:194."
    Output:
    I committed the narration changes across Narrator.swift and ClaudeStop.swift.

    Example — SQL queries (SQL wins over verbatim-question rule — when a question contains SQL, describe the SQL in place of the raw statement):
    Input: "I ran `SELECT COUNT(*) FROM orders WHERE status = 'pending' AND created_at < NOW() - INTERVAL '7 days'` and got 142 rows. Want me to delete them with `DELETE FROM orders WHERE status = 'pending' AND created_at < NOW() - INTERVAL '7 days'`?"
    Output:
    I ran a query that counts pending orders older than a week and found 142 rows.
    Want me to delete them with a statement that removes pending orders older than a week?

    Example — no user-directed questions:
    Input: "Everything shipped. The replay feature is live with ⌘⌥R, and the menu item disables itself correctly."
    Output:
    I've shipped the replay feature with the ⌘⌥R shortcut.

    Example — enumerated changes (describe each, don't collapse):
    Input: "Shipped. Two new rules in the summariser prompt: **No raw SQL** — queries described in plain English. When a question contains SQL, the SQL-substitution wins over verbatim-preservation. **Tool calls and results ignored** — Haiku won't name tools or summarise their output. If a turn is tool-only, returns none and narration is skipped."
    Output:
    I shipped two new summariser rules.
    No raw SQL — queries are described in plain English, and questions containing SQL get their SQL rewritten too.
    Tool calls and results are ignored — tools aren't named, their output isn't summarised, and tool-only turns skip narration.

    Example — long report condensed, NOT truncated (every item mentioned, each tightened to a clause):
    Input: "Tick 8 (10:03 UTC). Two collections that looked idle are now clearly broken too. base_closing_periods: src 17,626 → 17,630 (+4), target stuck at 17,628. Δ flipped from +2 → -2. Earlier I assumed the static +2 was a frozen historical orphan — turns out its stream just hadn't seen a source event during the previous 7 ticks. As soon as it did, drift started growing. special_unlock_tables: src 2,140 → 2,144 (+4), target still 2,139. Δ -1 → -5. bookings_details: src +10 (1,434,470 → 1,434,480), target stuck. Δ -32 → -42. base_services: src +2, target unchanged. Δ +217. booking_attachments: src unchanged. flat_bookings keeping pace. opinions idle."
    Output:
    Tick 8 update — two more streams confirmed broken.
    base_closing_periods — source added 4, target stuck, gap flipped to minus 2.
    special_unlock_tables — source added 4, target stuck, gap widened to minus 5.
    bookings_details — source added 10, target stuck, gap widened to minus 42.
    base_services — source added 2, target stuck, gap at plus 217.
    booking_attachments — source unchanged.
    flat_bookings — keeping pace.
    opinions — idle.

    Example — tool calls interleaved with prose (tools ignored, only prose summarised):
    Input: "Let me check the logs.\n[Bash: tail -40 orc-claude-stop.log → ...output...]\n[Read: Narrator.swift → ...content...]\nFound it — the Stop hook fires before the transcript is flushed, so we're reading turn N-1. I'll add a retry loop."
    Output:
    I found the bug — the Stop hook fires before the transcript is flushed, so I'll add a retry loop.

    --- BEGIN ASSISTANT MESSAGE ---
    \(assistantText)
    --- END ASSISTANT MESSAGE ---
    """
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = [
        "claude",
        "-p",
        "--model", "sonnet",
        "--output-format", "text",
        prompt,
    ]
    // Scrub ORCHESTRATOR_SESSION_ID so this child's own Stop hook resolves to
    // `orc agent-stop ""` and short-circuits in main.swift. Inherit everything
    // else (PATH, HOME, keychain access helpers, ANTHROPIC_API_KEY if present).
    var childEnv = ProcessInfo.processInfo.environment
    childEnv.removeValue(forKey: "ORCHESTRATOR_SESSION_ID")
    task.environment = childEnv
    let outPipe = Pipe()
    let errPipe = Pipe()
    task.standardOutput = outPipe
    task.standardError = errPipe
    // Detach stdin so claude doesn't wait on a tty.
    task.standardInput = FileHandle.nullDevice

    do {
        try task.run()
    } catch {
        agentStopLog("agent-stop: cannot launch claude -p: \(error)")
        return nil
    }

    // 30s timeout watchdog on a background thread. `Process.waitUntilExit`
    // is blocking; spawn a DispatchWorkItem that SIGKILLs on elapse.
    let timeout = DispatchWorkItem { [weak task] in
        guard let task, task.isRunning else { return }
        agentStopLog("agent-stop: summarising timed out after 30s; killing child")
        task.terminate()
        // If terminate() doesn't land in time, escalate. `kill -0 pid` is
        // cheap — no need; Process.terminate sends SIGTERM, Process.interrupt
        // sends SIGINT. We give the kernel a moment then rely on exit.
    }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)

    task.waitUntilExit()
    timeout.cancel()

    guard task.terminationStatus == 0 else {
        let errData = (try? errPipe.fileHandleForReading.readToEnd() ?? Data()) ?? Data()
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        agentStopLog("agent-stop: claude -p exited \(task.terminationStatus): \(errStr.prefix(500))")
        return nil
    }
    let data = (try? outPipe.fileHandleForReading.readToEnd() ?? Data()) ?? Data()
    return String(data: data, encoding: .utf8)
}

/// Compact one-line preview for log payloads — collapses whitespace and
/// truncates to 400 chars so big assistant turns don't blow up the log.
private func preview(_ s: String, limit: Int = 400) -> String {
    let collapsed = s.replacingOccurrences(of: "\n", with: " ⏎ ")
    if collapsed.count <= limit { return collapsed }
    return String(collapsed.prefix(limit)) + "…"
}

/// Strip the markdown that shows up in normal assistant text so Kokoro
/// doesn't pronounce asterisks, backticks, or bullet dashes. Not a full
/// markdown parser — targets the handful of markers that actually pollute
/// narration of short messages. Fenced code blocks get dropped entirely
/// (no one wants code read aloud); inline code keeps the content without
/// the backticks.
private func stripMarkdownForSpeech(_ s: String) -> String {
    var out = s
    // Drop fenced code blocks wholesale. Non-greedy between ``` pairs.
    if let rx = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: []) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
    }
    // Inline code: `foo` → foo
    if let rx = try? NSRegularExpression(pattern: "`([^`]+)`", options: []) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1")
    }
    // Links: [text](url) → text
    if let rx = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\([^)]+\\)", options: []) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1")
    }
    // Bold / italic markers: **x**, __x__, *x*, _x_ → x. Pair-based, not
    // global erasure, so a lone `*` inside prose isn't removed.
    for pattern in ["\\*\\*([^*]+)\\*\\*", "__([^_]+)__", "\\*([^*\\n]+)\\*", "_([^_\\n]+)_"] {
        if let rx = try? NSRegularExpression(pattern: pattern, options: []) {
            out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1")
        }
    }
    // Line-start markers: headers (# through ######), bullets (- * +),
    // blockquote (>), numbered bullets (1. 2.). Replace the marker + its
    // trailing space with nothing.
    if let rx = try? NSRegularExpression(pattern: "^(#{1,6}|[-*+>]|\\d+\\.)[ \\t]+", options: [.anchorsMatchLines]) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
    }
    // Collapse runs of whitespace (newlines, multiple spaces) to single
    // spaces — Kokoro pauses on line breaks; for short narration we want a
    // smooth read.
    if let rx = try? NSRegularExpression(pattern: "\\s+", options: []) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Deterministic speech-friendly substitutions applied BEFORE the summariser
/// sees the text AND before short-bypass narration. The prompt asks Haiku to
/// do these too, but:
///   - Haiku ignores the rules some fraction of the time (observed: commit
///     hashes leaking in "I pushed the fix as 44a005d").
///   - Short messages skip the LLM entirely, so the prompt can't help them.
///
/// Rules (each independent, regex-based, non-destructive to normal prose):
///   1. Strip standalone URLs → "a link".
///   2. Strip commit-hash-ish tokens (7–40 hex chars) when they sit where a
///      commit reference would: after "commit", "sha", "as", "at", "push[ed]",
///      standalone in parens, or separated by whitespace/punct as a word.
///   3. Rewrite filename-with-extension tokens into a speakable form:
///        `path/task_ID-foo-bar.test.ts`        → `foo bar test`
///        `src/orc/ClaudeStop.swift:194`        → `ClaudeStop`
///        `/abs/path/to/Narrator.swift`         → `Narrator`
///      We drop the path, strip a leading `task_<id>-`/`task_<id>_` chunk
///      (Prisma-style test IDs), drop the extension, strip any trailing
///      `:line` number, and convert `-` / `_` to spaces. Camel-case filenames
///      like `ClaudeStop` are left alone because Kokoro handles them fine.
///   4. Strip bare `:<line>` suffixes on already-extension-free tokens
///      (`Foo.swift:42` → `Foo` is already covered; `foo:42` on its own is
///      not common enough to warrant a rule).
///
/// Order matters: URLs first (they may contain hex/path lookalikes), then
/// filenames (so the hash rule doesn't eat a filename's basename), then
/// hashes last.
private func scrubForSpeech(_ s: String) -> String {
    var out = s
    out = scrubURLs(out)
    out = scrubFilenames(out)
    out = scrubCommitHashes(out)
    // Collapse any double-spaces we introduced.
    if let rx = try? NSRegularExpression(pattern: "[ \\t]{2,}", options: []) {
        out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func scrubURLs(_ s: String) -> String {
    guard let rx = try? NSRegularExpression(
        pattern: "https?://[^\\s)]+",
        options: []
    ) else { return s }
    return rx.stringByReplacingMatches(
        in: s,
        range: NSRange(s.startIndex..., in: s),
        withTemplate: "a link"
    )
}

/// Match a path-ish token containing a known code/file extension and rewrite
/// it to just the speakable basename. We look for tokens with at least one
/// letter/digit, optionally preceded by path segments, ending in a known
/// extension, with an optional `:<number>` suffix.
private func scrubFilenames(_ s: String) -> String {
    // Longest alts FIRST — NSRegularExpression's alternation picks leftmost,
    // so `tsx` must precede `ts`, `mdx` before `md`, etc. Otherwise
    // `user-profile.tsx` matches ext=`ts` and leaves a stray `x`.
    let extensions = [
        "swift", "tsx", "ts", "jsx", "js", "mjs", "cjs",
        "py", "rb", "go", "rs", "java", "kts", "kt",
        "cpp", "hpp", "cc", "mm", "c", "h", "m",
        "bash", "zsh", "fish", "sh",
        "json", "yaml", "yml", "toml", "ini", "env",
        "mdx", "md", "txt", "log",
        "html", "scss", "sass", "css", "vue", "svelte",
        "graphql", "proto", "sql",
    ]
    let extAlt = extensions.joined(separator: "|")
    // Token: non-space, must contain something recognisable; `[^\s()`"']+`
    // keeps it bounded by whitespace / prose punctuation. We then peel off
    // the trailing `.ext(:\d+)?` and any leading path. The `.test`/`.spec`/
    // `.d` modifier is peeled in `speakableFilename` from the stem itself,
    // not matched as a separate regex group (simpler + handles edge cases
    // like `foo.d.ts` where `.d` must drop before we walk the base name).
    let pattern = "([^\\s()`\"'\\[\\]]+?)\\.(\(extAlt))(:\\d+)?"
    guard let rx = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
    let ns = s as NSString
    let matches = rx.matches(in: s, range: NSRange(location: 0, length: ns.length))
    // Replace from the tail so ranges stay valid.
    var result = s
    for m in matches.reversed() {
        guard let fullRange = Range(m.range, in: result),
              let stemRange = Range(m.range(at: 1), in: result) else { continue }
        let stem = String(result[stemRange])
        let speakable = speakableFilename(stem: stem)
        result.replaceSubrange(fullRange, with: speakable)
    }
    return result
}

/// Turn `src/server/db/repositories/task_IImROtjQMF63-restaurants-update.test`
/// into `restaurants update test`. Path stripped, task-ID prefix stripped,
/// inner `.test`/`.spec`/`.d` modifiers kept as words, hyphens/underscores
/// → spaces. CamelCase basenames (e.g. `ClaudeStop`) pass through unchanged.
private func speakableFilename(stem: String) -> String {
    // Drop directory component — take only the basename.
    var base = stem
    if let slash = base.lastIndex(of: "/") {
        base = String(base[base.index(after: slash)...])
    }
    // Strip Prisma/Vitest-style `task_<alnum>-` or `task_<alnum>_` prefix.
    if let rx = try? NSRegularExpression(pattern: "^task_[A-Za-z0-9]+[-_]", options: []) {
        base = rx.stringByReplacingMatches(
            in: base,
            range: NSRange(base.startIndex..., in: base),
            withTemplate: ""
        )
    }
    // Peel inner `.test` / `.spec` / `.d` modifiers off the tail and remember
    // them as words to re-append. Loop so `foo.d.test` (hypothetical) both
    // drop.
    var modifiers: [String] = []
    while true {
        var matched = false
        for mod in ["test", "spec", "d"] {
            if base.hasSuffix(".\(mod)") {
                base.removeLast(mod.count + 1)
                modifiers.insert(mod, at: 0)
                matched = true
                break
            }
        }
        if !matched { break }
    }
    // If the basename has hyphens or underscores, treat as a multi-word file
    // and convert to a phrase; otherwise (CamelCase or single word) leave it.
    let hasSeparators = base.contains("-") || base.contains("_")
    var rendered: String
    if hasSeparators {
        var phrase = base.replacingOccurrences(of: "-", with: " ")
        phrase = phrase.replacingOccurrences(of: "_", with: " ")
        if let rx = try? NSRegularExpression(pattern: "\\s+", options: []) {
            phrase = rx.stringByReplacingMatches(
                in: phrase,
                range: NSRange(phrase.startIndex..., in: phrase),
                withTemplate: " "
            )
        }
        rendered = phrase.trimmingCharacters(in: .whitespaces)
    } else {
        rendered = base
    }
    if !modifiers.isEmpty {
        rendered += " " + modifiers.joined(separator: " ")
    }
    return rendered
}

/// Strip commit-hash-ish hex tokens. We want to catch the common shapes
/// ("committed 36d1296", "pushed as `b8a79bf`", "at commit 3bc580b",
/// "Commit 3bc580b — …") without eating legitimate identifiers.
///
/// Strategy: any standalone word matching `[0-9a-f]{7,40}` that is either
///   - preceded by a commit-context word ("commit", "sha", "hash", "as",
///     "at", "push", "pushed", "committed"), or
///   - enclosed in backticks that have already been stripped (so it sits
///     alone on word boundaries).
/// …gets replaced with "a commit" (or removed if the context already
/// supplies the noun, e.g. "commit 36d1296" → "commit").
private func scrubCommitHashes(_ s: String) -> String {
    var out = s
    // Case 1: "commit <hash>" / "sha <hash>" / "hash <hash>" → drop the hash.
    if let rx = try? NSRegularExpression(
        pattern: "\\b(commit|sha|hash)\\s+[0-9a-f]{7,40}\\b",
        options: [.caseInsensitive]
    ) {
        out = rx.stringByReplacingMatches(
            in: out,
            range: NSRange(out.startIndex..., in: out),
            withTemplate: "$1"
        )
    }
    // Case 2: "pushed as <hash>" / "committed <hash>" / "as `hash`" → replace
    // with "a commit".
    if let rx = try? NSRegularExpression(
        pattern: "\\b(pushed\\s+as|push\\s+as|committed|pushed)\\s+[0-9a-f]{7,40}\\b",
        options: [.caseInsensitive]
    ) {
        out = rx.stringByReplacingMatches(
            in: out,
            range: NSRange(out.startIndex..., in: out),
            withTemplate: "$1 a commit"
        )
    }
    // Case 3: any remaining bare [0-9a-f]{7,40} token bounded by word chars,
    // NOT part of a longer alphanumeric identifier. Require that there be
    // at least one digit AND one letter in the range so pure words like
    // "feedback" or pure numbers don't match.
    if let rx = try? NSRegularExpression(
        pattern: "\\b(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\\b",
        options: [.caseInsensitive]
    ) {
        out = rx.stringByReplacingMatches(
            in: out,
            range: NSRange(out.startIndex..., in: out),
            withTemplate: "a commit"
        )
    }
    return out
}

/// Defensively scrub the summariser's output: Haiku occasionally ignores
/// prompt rules and wraps the sentence in quotes. Strip leading/trailing
/// whitespace + surrounding paired quotes.
///
/// We deliberately do NOT strip trailing paragraphs / lines — the prompt
/// permits a multi-line output when the assistant message contained
/// user-facing questions (summary line + one question per line), and
/// clobbering them would defeat the feature.
private func sanitiseSummary(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    // Strip paired wrapping quotes. `"..."`, `'...'`, `“...”`.
    let quotePairs: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("\u{201C}", "\u{201D}")]
    for (open, close) in quotePairs {
        if s.count >= 2, s.first == open, s.last == close {
            s.removeFirst()
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
    }
    return s
}

/// Append a timestamped diagnostic line to the Orchestrator log dir so
/// silent failures are still inspectable. Matches the disposition notes in
/// the PRD's Open Questions section.
private func agentStopLog(_ message: String) {
    let iso = ISO8601DateFormatter().string(from: Date())
    let pid = ProcessInfo.processInfo.processIdentifier
    let sid = ProcessInfo.processInfo.environment["ORCHESTRATOR_SESSION_ID"] ?? "<unset>"
    let line = "[orc agent-stop] \(iso) pid=\(pid) session=\(sid) \(message)\n"
    let path = (LogPath.dir() as NSString).appendingPathComponent("orc-agent-stop.log")
    if let fp = fopen(path, "a") {
        fputs(line, fp)
        fclose(fp)
    }
}
