import Foundation
import OrchestratorCore
import OrchestratorShared

/// `docs_kb_usage { session?, days? }`: what agents searched for, opened and wrote in the
/// project's knowledge base, so a supervisor can check that a worker read the documents its
/// brief named instead of taking its word. Read-only; the report is read on the recorder's
/// queue and built on a global one, never on the main actor.
enum KnowledgeUsageCommand {
    static let defaultDays = 30
    static let maxDays = 365
    /// `documents`: the most opened ones.
    static let maxDocuments = 20
    /// `agents`: the latest ones.
    static let maxAgents = 50
    /// How many agents an "unknown session" error names.
    static let maxNamedAgents = 20
    /// `nudges`: the latest homework nudges.
    static let maxNudges = 50

    static func run(_ args: [String: AnyCodable], _ docs: URL, project: UUID, usage: KnowledgeUsageRecorder?,
                    reads: HomeworkReads? = nil, now: Date = Date()) async throws -> [String: Any] {
        guard let usage else {
            throw CommandError("docs_kb_usage: knowledge base analytics is unavailable in this app run (its database could not be opened), so nothing was recorded. Check the worker's reading from its result instead.")
        }
        let days = min(max(ProjectDocsControlHandlers.int(args, "days") ?? defaultDays, 1), maxDays)
        let report = await usage.report(project: project, docs: docs, period: .days(days), now: now)

        var agents = report.agents
        let wanted = ProjectDocsControlHandlers.string(args, "session")
        if let wanted {
            agents = try matching(wanted, in: agents, days: days)
        }
        // The homework check's nudges in the period, of the agents asked for, with what was
        // read after each item (worked out now, from the read list).
        var nudges = await HomeworkNudgeReport.rows(usage: usage, reads: reads, project: project,
                                                    since: KnowledgeUsageReport.Period.days(days).start(now: now))
        if wanted != nil {
            let sessions = Set(agents.map(\.session))
            nudges = nudges.filter { sessions.contains($0.record.session) }
        }

        let dates = ISO8601DateFormatter()
        // A slug that was used in the period and deleted since has a row too (`exists` false):
        // it is not a document any more, so it says `deleted` and is never "never opened".
        let totals = report.totals
        // Plain arrays and dictionaries only: the result is encoded as JSON.
        let agentRows: [[String: Any]] = agents.prefix(maxAgents).map { agent in
            var row: [String: Any] = [
                "session": agent.session.uuidString, "agent": agent.agent,
                "searches": agent.searches, "opens": agent.opens, "writes": agent.writes, "code_edits": agent.codeEdits,
                "started_with_index": agent.startedWithIndex,
                "opened": agent.opened, "queries": agent.queries,
                "last_seen": dates.string(from: agent.lastSeen),
            ]
            if let read = agent.readBeforeFirstEdit { row["read_before_first_edit"] = read }
            return row
        }
        // The report's order: most opened first.
        let documentRows: [[String: Any]] = report.documents.filter { $0.opens > 0 }.prefix(maxDocuments).map { document in
            var row: [String: Any] = ["slug": document.slug, "opens": document.opens, "agents": document.agents]
            if let last = document.lastOpened { row["last_opened"] = dates.string(from: last) }
            if !document.exists { row["deleted"] = true }
            return row
        }
        let neverOpened: [String] = report.documents.filter { $0.opens == 0 && $0.exists }.map(\.slug)
        let nudgeRows: [[String: Any]] = nudges.prefix(maxNudges).map { row in
            let n = row.record
            let items: [[String: Any]] = zip(n.items, row.readAfter).map { item, read in
                ["kind": item.kind.rawValue, "name": item.name, "words": item.words, "read_after": read]
            }
            var out: [String: Any] = [
                "at": dates.string(from: n.at), "session": n.session.uuidString, "agent": n.agent,
                "engine": n.engine, "trigger": n.trigger, "items": items, "words": n.excerpt,
                "not_followed": row.notFollowed,
            ]
            if let feature = n.feature { out["feature"] = feature }
            return out
        }
        return [
            "period_days": days,
            "totals": [
                "searches": totals.searches, "empty_searches": totals.emptySearches,
                "opens": totals.opens, "writes": totals.writes,
                "agents_that_edited_code": totals.agentsThatEditedCode,
                "agents_that_read_first": totals.agentsThatReadFirst,
                "agents_started_with_index": totals.agentsStartedWithIndex,
            ],
            "agents": agentRows,
            "documents": documentRows,
            "never_opened": neverOpened,
            "nudges": nudgeRows,
        ]
    }

    /// The rows `session` names: a terminal's UUID first, then its name (case-insensitive;
    /// every terminal that has it). None → an error naming the agents there are.
    static func matching(_ wanted: String, in agents: [KnowledgeUsageReport.AgentRow], days: Int) throws -> [KnowledgeUsageReport.AgentRow] {
        if let id = UUID(uuidString: wanted) {
            let rows = agents.filter { $0.session == id }
            if !rows.isEmpty { return rows }
        }
        let name = wanted.lowercased()
        let rows = agents.filter { $0.agent.lowercased() == name }
        if !rows.isEmpty { return rows }

        let period = days == 1 ? "today" : "the last \(days) days"
        guard !agents.isEmpty else {
            throw CommandError("docs_kb_usage: no agent \(wanted): no agent of this project was recorded in \(period). Raise `days` (max \(maxDays)), or the agent ran before analytics was recording.")
        }
        let named = agents.prefix(maxNamedAgents).map { agent in
            agent.agent.isEmpty ? agent.session.uuidString : "\(agent.agent) (\(agent.session.uuidString))"
        }
        let more = agents.count > maxNamedAgents ? ", and \(agents.count - maxNamedAgents) more" : ""
        throw CommandError("docs_kb_usage: no agent \(wanted) in \(period). `session` is a terminal's UUID or its name. Recorded agents, latest first: \(named.joined(separator: ", "))\(more).")
    }
}
