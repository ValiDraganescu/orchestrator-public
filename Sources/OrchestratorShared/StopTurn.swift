import Foundation

/// The assistant turn a `Stop` hook reports on: what `orc agent-stop`
/// narrates.
public struct StopTurn: Equatable {
    public let text: String
    /// The entry read from the transcript held a `tool_use` block. Only a
    /// transcript read can say so; the payload's text is the turn's end.
    public let isMidTurn: Bool
    /// The transcript entry's top-level `timestamp`, nil when it has none
    /// or the turn came from the payload.
    public let timestamp: Date?

    public init(text: String, isMidTurn: Bool, timestamp: Date?) {
        self.text = text
        self.isMidTurn = isMidTurn
        self.timestamp = timestamp
    }
}

/// Finds a `Stop` hook's assistant turn, as fast as the engine allows.
///
/// 1. **The payload's `last_assistant_message`** (Claude Code since at
///    least 2.1.327, whole even at 44k characters; Grok's
///    `lastAssistantMessage`). No wait, no file read.
/// 2. **Otherwise the transcript** (an older Claude Code). Claude Code's
///    TUI writes the turn's last entry to the JSONL about 100 ms *after*
///    the Stop hook starts (measured 2026-11-18 on 2.1.327: absent at
///    +3 ms, present at +100 ms), so the newest assistant entry is read
///    until it is at least as recent as `hookStart - slop`, 150 ms apart,
///    up to 7 reads (~1 s).
public enum StopTurnReader {
    public enum Source: String { case payload, transcript }

    public struct Reading: Equatable {
        public let turn: StopTurn
        /// Transcript reads after the first one (0 = the first was fresh).
        public let retries: Int
        public let source: Source
        /// The budget ran out and `turn` is the newest entry seen, maybe
        /// the previous turn's.
        public let gaveUp: Bool
    }

    /// Clock-drift allowance against Claude Code's transcript writer.
    public static let slop: TimeInterval = 2.0
    public static let maxReads = 7
    public static let retryInterval: TimeInterval = 0.15

    public static func read(payload: HookPayload, hookStart: Date) -> Reading? {
        if let text = payload.string("last_assistant_message") {
            return Reading(turn: StopTurn(text: text, isMidTurn: false, timestamp: nil),
                           retries: 0, source: .payload, gaveUp: false)
        }
        // Grok's transcript is not Claude's format.
        guard payload.engine != "grok", let path = payload.string("transcript_path") else { return nil }
        let floor = hookStart.addingTimeInterval(-slop)
        var last: StopTurn?
        for attempt in 0..<maxReads {
            if let contents = try? String(contentsOfFile: path, encoding: .utf8), let turn = lastAssistantTurn(inTranscript: contents) {
                last = turn
                // No timestamp (old transcripts): nothing tells stale from
                // fresh, so take the first read.
                guard let ts = turn.timestamp, ts < floor else {
                    return Reading(turn: turn, retries: attempt, source: .transcript, gaveUp: false)
                }
            }
            if attempt < maxReads - 1 { usleep(UInt32(retryInterval * 1_000_000)) }
        }
        // A missed narration is worse than a stale one.
        return last.map { Reading(turn: $0, retries: maxReads, source: .transcript, gaveUp: true) }
    }

    /// The last assistant entry of a Claude Code JSONL transcript: its
    /// `text` blocks joined with a space, and whether it held a `tool_use`.
    public static func lastAssistantTurn(inTranscript contents: String) -> StopTurn? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter()
        for line in contents.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                continue
            }
            // {type: "assistant", message: {role: "assistant", content: [...]}},
            // or a bare message.
            let message = (obj["message"] as? [String: Any])
                ?? ((obj["role"] as? String) == "assistant" ? obj : nil)
            guard let message, (message["role"] as? String) == "assistant",
                  let blocks = message["content"] as? [[String: Any]] else { continue }
            var isMidTurn = false
            var parts: [String] = []
            for block in blocks {
                switch block["type"] as? String {
                case "tool_use": isMidTurn = true
                case "text": if let t = block["text"] as? String { parts.append(t) }
                default: break
                }
            }
            let ts = (obj["timestamp"] as? String).flatMap { iso.date(from: $0) ?? isoNoFrac.date(from: $0) }
            return StopTurn(text: parts.joined(separator: " "), isMidTurn: isMidTurn, timestamp: ts)
        }
        return nil
    }
}
