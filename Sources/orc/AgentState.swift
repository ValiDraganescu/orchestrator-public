import Foundation
import OrchestratorShared

/// Entry point for `orc agent-state <terminal-uuid>`, run by the activity
/// hooks listed in `AgentActivity.hookSubscriptions` (UserPromptSubmit,
/// Notification, Pre/PostToolUse, Stop, StopFailure) — Claude Code's and
/// Grok Build's alike (Grok reads the same `.claude/settings.local.json`).
/// Reads the hook's JSON payload from stdin (`HookPayload` normalizes the
/// two engines' spellings) and relays the fields the app's activity
/// reducer needs as one `agent_state` request.
///
/// Silent and best-effort like `agent-stop`: it runs on every tool call,
/// so it must never print, block, or fail the hook — every error path
/// exits 0.
func runAgentState(_ rest: [String]) {
    guard let terminalID = UUID(uuidString: rest.first ?? ""),
          let socketPath = OrcEnv.socketPath else { return }
    let stdinData = FileHandle.standardInput.readDataToEndOfFile()
    guard let payload = HookPayload(data: stdinData),
          let event = payload.eventName else { return }
    // Grok fires Stop once more when it quits; that is not a finished turn.
    if event == "Stop", payload.isQuitStop { return }

    var args: [String: AnyCodable] = [
        "session_id": AnyCodable(terminalID.uuidString),
        "event": AnyCodable(event),
    ]
    for key in ["notification_type", "tool_name", "message"] {
        if let v = payload.string(key) { args[key] = AnyCodable(v) }
    }
    // PostToolUse of a file tool, a search, or a Bash command about the
    // knowledge folder: what knowledge base analytics needs (and Claude's
    // name for a Grok tool). Nothing for any other tool or command.
    for (key, value) in payload.toolUseFields() { args[key] = AnyCodable(value) }
    // Only the closing paragraph matters for the "asked a question" check;
    // cap what crosses the socket.
    if let last = payload.string("last_assistant_message") {
        args["last_assistant_message"] = AnyCodable(String(last.suffix(4000)))
    }
    // Stop: work still running in the background, so the app can tell
    // "done" from "waiting on my test run". Re-encoded as a JSON string
    // with only the fields the reducer reads.
    if let tasks = payload.array("background_tasks"), !tasks.isEmpty {
        let slim: [[String: String]] = tasks.prefix(20).map { task in
            var out: [String: String] = [:]
            for key in ["type", "description", "command"] {
                if let v = task[key] as? String, !v.isEmpty { out[key] = String(v.prefix(300)) }
            }
            return out
        }
        if let data = try? JSONSerialization.data(withJSONObject: slim),
           let json = String(data: data, encoding: .utf8) {
            args["background_tasks"] = AnyCodable(json)
        }
    }
    guard let client = try? Client(socketPath: socketPath) else { return }
    _ = try? client.request(Request(cmd: "agent_state", args: args))
}
