import Foundation
import OrchestratorCore
import OrchestratorShared

// The findings and capture commands of the `db_*` surface. Glued into the
// one `DatabaseCommandHandlers` closure by the agent-surface handlers.
// Every command is scoped to the caller's project (the socket's project),
// and only connections an agent may read (`agentsMayRead`) answer.
//
//   db_findings       { connection?, format?, include_closed?, refresh? }
//                     -> { findings: [Finding], count, text?, captures: [Capture] }
//   db_capture_start  { connection, hours, repeat_weekly? }
//                     -> { capture: Capture, readiness: [Check] }
//   db_capture_status { connection? }
//                     -> { captures: [Capture], readiness?: [Check] }
//
// Finding: { id, connection, severity, category, title, summary, status,
// is_new, seen_on, stats: [{label, value}], evidence, direction, check_sql,
// first_seen, last_seen, aside_reason? }. Capture: { id, connection,
// status, mode, started_at, ends_at, finished_at?, readings,
// missed_readings, repeats_weekly, message?, summary? }.
public enum DatabaseFindingsCommands {
    public static let names: Set<String> = ["db_findings", "db_capture_start", "db_capture_status"]

    public static func handlers(store: DatabaseExplorerStore) -> [String: DatabaseCommandHandlers.Handler] {
        [
            "db_findings": { [weak store] request, context in
                guard let store else { throw CommandError("Databases are not available.") }
                return try await findings(store, request, context)
            },
            "db_capture_start": { [weak store] request, context in
                guard let store else { throw CommandError("Databases are not available.") }
                return try await captureStart(store, request, context)
            },
            "db_capture_status": { [weak store] request, context in
                guard let store else { throw CommandError("Databases are not available.") }
                return try await captureStatus(store, request, context)
            },
        ]
    }

    // MARK: - Commands

    @MainActor
    static func findings(_ store: DatabaseExplorerStore, _ request: Request, _ context: CommandContext) async throws -> AnyCodable? {
        let args = request.args ?? [:]
        let connections = try readable(store, named: args["connection"]?.string, projectID: context.projectID, required: false)
        let format = try args["format"]?.string.map(copyFormat)
        let includeClosed = args["include_closed"]?.bool ?? false
        if args["refresh"]?.bool == true {
            for c in connections { _ = try await store.structuralFindings(connectionID: c.id) }
        }
        var list: [(DatabaseFinding, DatabaseConnection)] = []
        for c in connections {
            for f in store.findings(connectionID: c.id) where includeClosed || f.status == .open {
                list.append((f, c))
            }
        }
        var out: [String: Any] = [
            "findings": list.map { finding($0.0, connection: $0.1) },
            "count": list.count,
            "captures": connections.compactMap { c in
                store.captures[c.projectID]?.first { $0.connectionID == c.id }.map { capture($0, connection: c) }
            },
        ]
        if let format {
            let names = Dictionary(list.map { ($0.0.connectionID, $0.1.name) }, uniquingKeysWith: { a, _ in a })
            out["text"] = FindingFormatter.formatAll(list.map(\.0), as: format, connectionName: { names[$0.connectionID] ?? "" })
        }
        if list.isEmpty {
            out["message"] = "No findings yet. db_capture_start records what runs; db_findings with refresh: true runs the structural checks now."
        }
        return AnyCodable(out)
    }

    @MainActor
    static func captureStart(_ store: DatabaseExplorerStore, _ request: Request, _ context: CommandContext) async throws -> AnyCodable? {
        let args = request.args ?? [:]
        guard let name = args["connection"]?.string, !name.isEmpty else { throw CommandError("connection required") }
        guard let hours = args["hours"]?.double, hours > 0 else { throw CommandError("hours required (1 to 168; 24 is the usual window)") }
        guard hours <= 168 else { throw CommandError("hours: at most 168 (a week)") }
        let connection = try readable(store, named: name, projectID: context.projectID, required: true)[0]
        let checks = await store.readiness(connectionID: connection.id)
        if let blocking = checks.first(where: { $0.level == .blocking }) {
            throw CommandError("\(blocking.title)\(blocking.detail.map { ": " + $0 } ?? "")")
        }
        do {
            let started = try await store.startCapture(connectionID: connection.id, window: hours * 3_600,
                                                       repeatWeekly: args["repeat_weekly"]?.bool ?? false)
            return AnyCodable([
                "capture": capture(started, connection: connection),
                "readiness": checks.filter { $0.level != .ok }.map(check),
                "message": "Capturing \(connection.name) for \(FindingText.window(hours * 3_600)). Readings are taken hourly while "
                    + "Orchestrator runs; findings update after each. db_capture_status shows progress, db_findings the results.",
            ] as [String: Any])
        } catch let error as DatabaseClientError {
            throw CommandError(error.message)
        }
    }

    @MainActor
    static func captureStatus(_ store: DatabaseExplorerStore, _ request: Request, _ context: CommandContext) async throws -> AnyCodable? {
        let args = request.args ?? [:]
        let named = args["connection"]?.string
        let connections = try readable(store, named: named, projectID: context.projectID, required: false)
        var out: [String: Any] = [
            "captures": connections.flatMap { c in
                (store.captures[c.projectID] ?? []).filter { $0.connectionID == c.id }.prefix(5).map { capture($0, connection: c) }
            },
        ]
        if named != nil, let c = connections.first {
            out["readiness"] = await store.readiness(connectionID: c.id).map(check)
        }
        return AnyCodable(out)
    }

    // MARK: - Helpers

    /// The connections an agent may read: the one named, or all of the
    /// project's (`required` refuses a missing name).
    @MainActor
    static func readable(_ store: DatabaseExplorerStore, named: String?, projectID: UUID, required: Bool) throws -> [DatabaseConnection] {
        let all = store.connections(of: projectID)
        if let named, !named.isEmpty {
            guard let c = store.connection(named: named, projectID: projectID) else {
                let known = all.map(\.name).joined(separator: ", ")
                throw CommandError("No connection named \(named) in this project\(known.isEmpty ? "" : " (connections: \(known))").")
            }
            guard c.agentsMayRead else { throw CommandError("Agent access to \(c.name) is off (the connection sheet sets it).") }
            return [c]
        }
        if required { throw CommandError("connection required") }
        return all.filter(\.agentsMayRead)
    }

    static func copyFormat(_ name: String) throws -> FindingCopyFormat {
        switch name.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "markdown", "md": return .markdown
        case "issue": return .issue
        case "agent_prompt", "agentprompt", "prompt": return .agentPrompt
        case "one_line", "oneline", "line": return .oneLine
        default: throw CommandError("format: markdown, issue, agent_prompt or one_line")
        }
    }

    private static let iso = ISO8601DateFormatter()

    static func finding(_ f: DatabaseFinding, connection: DatabaseConnection) -> [String: Any] {
        var out: [String: Any] = [
            "id": f.id, "connection": connection.name, "severity": f.severity.rawValue, "category": f.category.rawValue,
            "title": f.title, "summary": f.summary, "status": f.status.rawValue, "is_new": f.isNew, "seen_on": f.seenOn,
            "stats": f.stats.map { ["label": $0.label, "value": $0.value] }, "evidence": f.evidence, "direction": f.direction,
            "check_sql": f.checkSQL, "first_seen": iso.string(from: f.firstSeen), "last_seen": iso.string(from: f.lastSeen),
        ]
        if let reason = f.asideReason { out["aside_reason"] = reason }
        return out
    }

    static func capture(_ c: Capture, connection: DatabaseConnection) -> [String: Any] {
        var out: [String: Any] = [
            "id": c.id.uuidString, "connection": connection.name, "status": c.isScheduled ? "scheduled" : c.status.rawValue,
            "mode": c.mode.rawValue, "started_at": iso.string(from: c.startedAt), "ends_at": iso.string(from: c.endsAt),
            "readings": c.readings, "missed_readings": c.missedReadings, "repeats_weekly": c.repeatsWeekly ?? false,
        ]
        if let d = c.finishedAt { out["finished_at"] = iso.string(from: d) }
        if let m = c.message { out["message"] = m }
        if let s = c.summary {
            out["summary"] = [
                "query_shapes": s.queryShapes, "calls": s.calls, "total_time_ms": s.totalTimeMs, "top_five_share": s.topFiveShare,
                "evicted": s.evicted, "restarted": s.restarted, "stats_reset": s.statsReset,
                "hourly_ms": s.hourly.map { $0.map { $0 as Any } ?? NSNull() },
            ] as [String: Any]
        }
        return out
    }

    static func check(_ c: ReadinessCheck) -> [String: Any] {
        var out: [String: Any] = ["id": c.id, "title": c.title, "level": c.level.rawValue]
        if let d = c.detail { out["detail"] = d }
        if let r = c.request { out["request"] = r }
        return out
    }
}
