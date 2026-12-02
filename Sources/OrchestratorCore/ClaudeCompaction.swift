import Foundation

/// Remote `/compact` for a Claude terminal — the `compact_terminal` control
/// command / MCP tool.
///
/// A channel message saying "/compact" is just text to the recipient's model;
/// Claude Code only runs a slash command typed at its own prompt. So the app
/// types it into the target's PTY, exactly like a keyboard would. Verified
/// against Claude Code 2.1.280: idle → compacts at once; mid-turn → the
/// input is QUEUED ("Press up to edit queued messages") and runs when the
/// turn ends, so an agent can compact itself too.
///
/// Completion is observed, not guessed: after compacting, Claude Code fires
/// `SessionStart` again with `"source":"compact"` (same `session_id`). Our
/// hook runs `orc session`, which forwards `source` on
/// `set_agent_session`; the server then drains this ledger and notifies
/// each requester over the channel.
public enum ClaudeCompaction {
    /// Delay between typing the command and pressing Return — the same beat
    /// `AssistantVoiceController.deliver` gives the TUI to render typed input.
    static let submitDelayNanoseconds: UInt64 = 500_000_000

    /// The line typed at the prompt. Instructions are flattened to one line
    /// and stripped of control characters: a newline would submit early and
    /// an ESC could drive the TUI (ESC interrupts a running turn).
    public static func commandLine(instructions: String?) -> String {
        let cleaned = (instructions ?? "").unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return cleaned.isEmpty ? "/compact" : "/compact \(cleaned)"
    }

    /// Type `line` at the target's prompt, then Return after a short beat.
    @MainActor
    static func type(_ line: String, into view: TerminalHostView) {
        view.send(txt: line)
        Task { @MainActor [weak view] in
            try? await Task.sleep(nanoseconds: submitDelayNanoseconds)
            view?.send(txt: "\r")
        }
    }

    /// Content of the completion notice sent to a requester.
    static func completionNotice(targetTitle: String, targetAddress: String, isSelf: Bool) -> String {
        if isSelf {
            return "COMPACTED: your context was compacted as you requested. Continue your current task from the summary."
        }
        return "COMPACTED: \(targetTitle) (\(targetAddress)) finished compacting its context."
    }
}

/// Outstanding `compact_terminal` requests, keyed by target terminal. Drained
/// when the target's `SessionStart(source: compact)` arrives. Entries older
/// than `ttl` are dropped on every access — a `/compact` that never ran
/// (e.g. nothing to compact yet) must not leave a stale notice that a later
/// auto-compaction would fire hours afterwards. Main-actor use only (owned
/// by `ControlServer`, touched from its `@MainActor` command handlers).
final class CompactionLedger {
    struct Pending: Equatable {
        let requester: UUID?
        let requestedAt: Date
    }

    static let ttl: TimeInterval = 60 * 60

    private var pending: [UUID: [Pending]] = [:]

    func record(target: UUID, requester: UUID?, at now: Date = Date()) {
        prune(now: now)
        pending[target, default: []].append(Pending(requester: requester, requestedAt: now))
    }

    /// Remove and return the live requests for `target`.
    func take(target: UUID, at now: Date = Date()) -> [Pending] {
        prune(now: now)
        return pending.removeValue(forKey: target) ?? []
    }

    func pendingCount(target: UUID) -> Int { pending[target]?.count ?? 0 }

    private func prune(now: Date) {
        for (target, list) in pending {
            let live = list.filter { now.timeIntervalSince($0.requestedAt) < Self.ttl }
            pending[target] = live.isEmpty ? nil : live
        }
    }
}
