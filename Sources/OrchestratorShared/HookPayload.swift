import Foundation

/// One Claude Code or Grok Build hook payload, read the same way for both.
///
/// Grok sends Claude's own keys for identity (`hook_event_name` with
/// Claude's PascalCase value, `session_id`, `transcript_path`, `tool_name`)
/// but its event-specific fields only in camelCase (`lastAssistantMessage`,
/// `backgroundTasks`, `notificationType`, …). `string(_:)` / `array(_:)`
/// take the snake_case name and fall back to its camelCase spelling.
/// Grok also sets `GROK_HOOK_EVENT` in the hook's environment.
public struct HookPayload {
    public let raw: [String: Any]
    /// "grok" when Grok Build fired the hook, else "claude".
    public let engine: String

    public init?(data: Data, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        raw = obj
        let grok = environment["GROK_HOOK_EVENT"].map { !$0.isEmpty } ?? false
            || obj["hookEventName"] != nil
        engine = grok ? "grok" : "claude"
    }

    /// Claude-spelled event name ("Stop", "SessionStart", …) for both engines.
    public var eventName: String? { string("hook_event_name") }

    /// Grok fires one more Stop when the CLI quits (`reason: "shutdown"`).
    /// It ends the process, not a turn: no "finished" badge, no narration.
    public var isQuitStop: Bool { string("reason") == "shutdown" }

    public func string(_ snake: String) -> String? {
        for key in [snake, Self.camelCase(snake)] {
            if let v = raw[key] as? String, !v.isEmpty { return v }
        }
        return nil
    }

    public func array(_ snake: String) -> [[String: Any]]? {
        for key in [snake, Self.camelCase(snake)] {
            if let v = raw[key] as? [[String: Any]] { return v }
        }
        return nil
    }

    static func camelCase(_ snake: String) -> String {
        let parts = snake.split(separator: "_")
        guard let first = parts.first else { return snake }
        return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }
}
