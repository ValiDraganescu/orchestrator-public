import Foundation

/// What `orc homework <terminal id>` does with a hook payload (feature `homework-check`, D6,
/// D9, D11 of its `decisions.md`). In `OrchestratorShared` because both `orc` (the hook) and the
/// app (`ensureProjectHook`, the hook's `timeout`) use it. The hook's contract: it prints a reply only when the app sent a nudge,
/// and prints nothing in every other case (the check off, no answer within `wait`, any error).
public enum HomeworkHook {
    /// How long the hook waits for the app's answer before it lets the agent go on.
    public static let wait: TimeInterval = 3
    /// The hook entry's `timeout` (seconds), a little above `wait`: the engine kills a hook past it.
    public static let hookTimeout = 5
    /// A pushed channel message's prompt (spike Q4): agents' messages are not checked, and a
    /// comment from the Features tool window arrives this way with the app's note already in it (D11).
    public static let channelPrefix = "<channel source=\"orchestrator\""
    /// Grok's `lastAssistantMessage` is at most 32,768 characters; Claude's arrives whole, but
    /// its turn is read from the transcript. What crosses the socket is capped.
    public static let maxText = 64_000

    /// The `homework_check` arguments for one hook call; nil when the hook should stay silent
    /// without asking the app:
    /// - not a Stop or UserPromptSubmit (or Grok's quit Stop);
    /// - a Stop while the agent already continues because of a hook (once per turn, D9);
    /// - a channel message (D11), or an empty prompt;
    /// - a prompt typed into Grok: Grok discards a UserPromptSubmit hook's output (D12).
    public static func request(terminal: UUID, payload: HookPayload) -> [String: AnyCodable]? {
        guard let event = payload.eventName else { return nil }
        var args: [String: AnyCodable] = [
            "session_id": AnyCodable(terminal.uuidString),
            "event": AnyCodable(event),
            "engine": AnyCodable(payload.engine),
        ]
        switch event {
        case "Stop":
            if payload.isQuitStop || payload.bool("stop_hook_active") { return nil }
            // Grok: the turn's text. Claude: the transcript holds the whole turn (its last
            // message is only the last text), the message goes along for when it can't be read.
            let last = payload.string("last_assistant_message")
            let transcript = payload.engine == "grok" ? nil : payload.string("transcript_path")
            guard last != nil || transcript != nil else { return nil }
            if let last { args["text"] = AnyCodable(String(last.prefix(maxText))) }
            if let transcript { args["transcript_path"] = AnyCodable(transcript) }
        case "UserPromptSubmit":
            guard payload.engine != "grok",
                  let prompt = payload.string("prompt"),
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(channelPrefix) else { return nil }
            args["text"] = AnyCodable(String(prompt.prefix(maxText)))
        default:
            return nil
        }
        return args
    }

    /// The hook's stdout for the app's nudge: context for the agent, never a block (a block
    /// shows "Stop hook reported a problem", spike Q7). Nil when there is nothing to print.
    public static func reply(event: String, nudge: String?) -> String? {
        guard let nudge, !nudge.isEmpty, event == "Stop" || event == "UserPromptSubmit" else { return nil }
        let object: [String: Any] = ["hookSpecificOutput": ["hookEventName": event, "additionalContext": nudge]]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension HookPayload {
    /// A boolean field in either spelling (`stop_hook_active` / `stopHookActive`); false when absent.
    public func bool(_ snake: String) -> Bool {
        for key in [snake, Self.camelCase(snake)] {
            if let v = raw[key] as? Bool { return v }
        }
        return false
    }
}
