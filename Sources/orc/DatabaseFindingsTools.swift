import Foundation
import MCP
import OrchestratorShared

/// `db_findings` / `db_capture_*` — the Databases tool window › Findings as
/// every Orchestrator agent sees it. The app answers over the control
/// socket (`DatabaseFindingsCommands` in `OrchestratorDatabases`); this
/// file is the MCP surface: the tool descriptions and the argument relay.
enum DatabaseFindingsTools {
    static let names: Set<String> = ["db_findings", "db_capture_start", "db_capture_status"]

    static let catalog: [Tool] = [
        Tool(name: "db_findings",
             description: "Database findings of the project you run in: problems a capture or the structural checks found in a connection (hot query shapes and sequential scans of big tables, function-wrapped columns without an expression index, leading-wildcard LIKE, unused / duplicate indexes, foreign keys without an index, bloat and stalled autovacuum, stale statistics, and what the capture couldn't see). Findings only describe: each has evidence (what was seen, with numbers), direction (where to look, never a fix to run) and check_sql (a read-only query that re-checks it); confirm with check_sql before proposing anything, and propose changes as SQL for the operator, never run them. `connection` (name) narrows to one connection, default every connection agents may read. `format` (markdown | issue | agent_prompt | one_line) adds `text`, all findings formatted to paste. `include_closed` adds set-aside and gone findings. `refresh: true` runs the structural checks first (no capture needed). Returns {findings: [{id (stable fingerprint: queries/seq-scan/<schema.table>/<cols>, indexes/unused/<schema.index>, …), connection, severity (high | medium | low | info), category, title, summary, status (open | setAside | gone), is_new (not in the previous capture), seen_on, stats, evidence, direction, check_sql, first_seen, last_seen, aside_reason?}], count, text?, captures (the latest per connection)}.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "connection": .object(["type": .string("string"), "description": .string("Connection name (as in the project's Databases). Default: all you may read.")]),
                    "format": .object(["type": .string("string"), "enum": .array([.string("markdown"), .string("issue"), .string("agent_prompt"), .string("one_line")])]),
                    "include_closed": .object(["type": .string("boolean"), "description": .string("Also list set-aside and gone findings (default false).")]),
                    "refresh": .object(["type": .string("boolean"), "description": .string("Run the structural checks first (indexes, foreign keys, bloat, stale statistics).")]),
                ]),
             ])),
        Tool(name: "db_capture_start",
             description: "Start a capture on one connection: Postgres's own statistics counters (pg_stat_statements, pg_stat_user_tables, pg_stat_user_indexes) read at the start, hourly while Orchestrator runs, and at the end; the differences are what ran in the window, and the findings come from them (db_findings). Reads only, through read-only transactions. `hours` is the window (24 is the usual one, at most 168); `repeat_weekly: true` schedules the same capture a week after each start. Refused when the connection can't be read or a capture is already running on it. Without pg_stat_statements the capture samples pg_stat_activity once a second instead (partial; the result's readiness says so, with the request to send whoever runs the server). Statistics are per server: a replica only sees its own traffic, so capture the primary for index findings. Returns {capture: {id, status, mode (statements | sampling), started_at, ends_at, readings, …}, readiness: [checks that aren't ok, with `request` texts]}.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "connection": .object(["type": .string("string")]),
                    "hours": .object(["type": .string("number"), "description": .string("The window in hours (24 usual, at most 168).")]),
                    "repeat_weekly": .object(["type": .string("boolean")]),
                ]),
                "required": .array([.string("connection"), .string("hours")]),
             ])),
        Tool(name: "db_capture_status",
             description: "Captures of the project's connections (or of `connection`): the running one with its readings so far, missed readings (hours the Mac slept, covered by the next reading) and the summary as it stands (query shapes, calls, database time, top-five share, hourly database time, evictions, restarts, stats resets), then the latest finished ones. With `connection`, also its readiness checks (pg_stat_statements, primary vs replica, query text privilege, generic plans, stats reset age, track_io_timing), each not-ok one with a polite `request` text for whoever runs the server. Returns {captures: [Capture], readiness?: [{id, title, level (ok | warning | blocking), detail?, request?}]}.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "connection": .object(["type": .string("string")]),
                ]),
             ])),
    ]
}

extension MCPServer {
    func databaseFindingsTool(_ name: String, args: [String: MCP.Value]) async -> CallTool.Result {
        var cmdArgs: [String: AnyCodable] = ["session_id": AnyCodable(sessionID.uuidString)]
        for key in ["connection", "format"] {
            if let v = args[key]?.stringValue, !v.isEmpty { cmdArgs[key] = AnyCodable(v) }
        }
        for key in ["include_closed", "refresh", "repeat_weekly"] {
            if let v = args[key]?.boolValue { cmdArgs[key] = AnyCodable(v) }
        }
        if let v = args["hours"]?.doubleValue { cmdArgs["hours"] = AnyCodable(v) }
        else if let v = args["hours"]?.intValue { cmdArgs["hours"] = AnyCodable(Double(v)) }
        if name == "db_capture_start" {
            if cmdArgs["connection"] == nil { return errorResult("connection required") }
            if cmdArgs["hours"] == nil { return errorResult("hours required (24 is the usual window)") }
        }
        return await relay(cmd: name, args: cmdArgs)
    }
}
