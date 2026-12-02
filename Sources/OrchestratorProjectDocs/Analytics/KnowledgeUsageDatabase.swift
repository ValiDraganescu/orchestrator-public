import Foundation
import SQLite3
import OrchestratorCore

// `<App Support>/kb-analytics.sqlite`: what agents searched, opened and wrote in every
// project's knowledge base, plus one row per agent terminal (rows scoped by project id).
// Same conventions as `PullRequestDatabase`: raw sqlite3, WAL, a `schema_meta` version row,
// every value bound, one recursive lock around every sqlite3_* call. Rows are never deleted
// by code. A schema change copies the file aside first (`SQLiteBackup`), then migrates; the
// copies are never deleted. v2 (2026-11-18): the homework check's `nudges`. v3 (2026-11-18):
// `nudges.read_after`, what was read after a nudge, stored when its conversation ended.

public enum KnowledgeUsageDatabaseError: Error, LocalizedError {
    case database(String)
    case fromFutureSchema(version: Int)

    public var errorDescription: String? {
        switch self {
        case .database(let message): return "kb-analytics.sqlite: \(message)"
        case .fromFutureSchema(let version): return "kb-analytics.sqlite was written by a newer Orchestrator (schema v\(version))"
        }
    }
}

/// What a batch adds to one agent terminal's row: the tool calls since the last write.
struct AgentToolCalls: Equatable, Sendable {
    var project: UUID
    var session: UUID
    var agent: String
    var firstSeen: Date
    var lastSeen: Date
    var toolCalls: Int
    var codeEdits: Int
    var firstCodeEditAt: Date?
}

public final class KnowledgeUsageDatabase: @unchecked Sendable {
    public static let currentSchemaVersion = 3

    public let databaseURL: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var transactions = 0

    /// Called at the start of every write transaction, on the writer's thread (tests: a slow or failing disk).
    var willWrite: (() throws -> Void)?
    /// How many write transactions this instance has started.
    var writeTransactions: Int {
        lock.lock(); defer { lock.unlock() }
        return transactions
    }

    /// `<App Support>/<namespace>/kb-analytics.sqlite`.
    public static func defaultURL() -> URL {
        Persistence.stateDirectory.appendingPathComponent("kb-analytics.sqlite")
    }

    public init(url: URL) throws {
        databaseURL = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (rc=\(rc))"
            if let handle { sqlite3_close(handle) }
            throw KnowledgeUsageDatabaseError.database(message)
        }
        db = opened
        sqlite3_busy_timeout(opened, 2_000)
        do {
            try execute("PRAGMA journal_mode = WAL;")
            let onDisk = try readSchemaVersion()
            if let onDisk, onDisk > Self.currentSchemaVersion {
                // Left exactly as it is: a newer app's file is not ours to change.
                throw KnowledgeUsageDatabaseError.fromFutureSchema(version: onDisk)
            }
            if onDisk == nil {
                for sql in Schema.statements + Schema.nudgeStatements { try execute(sql) }
                try writeSchemaVersion()
            } else if let onDisk, onDisk < Self.currentSchemaVersion {
                SQLiteBackup.backup(databaseURL: url, reason: "pre-migrate-v\(onDisk)-to-v\(Self.currentSchemaVersion)")
                try execute("BEGIN IMMEDIATE;")
                do {
                    // v1 → v2: the nudges table (made in its v3 shape); nothing of v1 changes.
                    // v2 → v3: the nudges' `read_after` column, NULL on every row: their
                    // conversations are read against the read lists until they end.
                    if onDisk < 2 {
                        for sql in Schema.nudgeStatements { try execute(sql) }
                    } else {
                        try execute("ALTER TABLE nudges ADD COLUMN read_after TEXT;")
                    }
                    try writeSchemaVersion()
                    try execute("COMMIT;")
                } catch {
                    try? execute("ROLLBACK;")
                    throw error
                }
            }
        } catch {
            sqlite3_close(opened)
            db = nil
            throw error
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func writeSchemaVersion() throws {
        try exec(sql: "INSERT INTO schema_meta (id, version) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET version = excluded.version;") { s in
            sqlite3_bind_int(s, 1, Int32(Self.currentSchemaVersion))
        }
    }

    // MARK: Writes

    public func record(_ event: KnowledgeUsageEvent) throws {
        try write(events: [event], agents: [])
    }

    public func noteToolCall(project: UUID, session: UUID, agent: String, at: Date, isCodeEdit: Bool) throws {
        try write(events: [], agents: [AgentToolCalls(
            project: project, session: session, agent: agent, firstSeen: at, lastSeen: at,
            toolCalls: 1, codeEdits: isCodeEdit ? 1 : 0, firstCodeEditAt: isCodeEdit ? at : nil
        )])
    }

    /// Everything of one batch in ONE transaction: the events, and each agent row created or added to.
    /// Settles come after the nudges, so a nudge stored in the same batch is settled too.
    func write(events: [KnowledgeUsageEvent], agents: [AgentToolCalls], nudges: [HomeworkNudgeRecord] = [],
               settles: [HomeworkNudgeSettle] = []) throws {
        if events.isEmpty, agents.isEmpty, nudges.isEmpty, settles.isEmpty { return }
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        transactions += 1
        try willWrite?()
        try execute("BEGIN IMMEDIATE;")
        do {
            if !events.isEmpty {
                let insert = try prepare(db, "INSERT INTO events (\(Schema.eventColumns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);")
                defer { sqlite3_finalize(insert) }
                for event in events {
                    let e = event.capped
                    sqlite3_bind_double(insert, 1, e.at.timeIntervalSince1970)
                    bindText(insert, 2, e.project.uuidString)
                    bindOptText(insert, 3, e.session?.uuidString)
                    bindText(insert, 4, e.agent)
                    bindText(insert, 5, e.kind.rawValue)
                    bindText(insert, 6, e.source.rawValue)
                    bindOptText(insert, 7, e.slug)
                    bindOptText(insert, 8, e.query)
                    bindText(insert, 9, Self.joined(e.hits))
                    if let count = e.hitCount { sqlite3_bind_int64(insert, 10, Int64(count)) } else { sqlite3_bind_null(insert, 10) }
                    try step(db, insert)
                }
            }
            if !agents.isEmpty {
                let upsert = try prepare(db, Schema.agentUpsert)
                defer { sqlite3_finalize(upsert) }
                for a in agents {
                    bindText(upsert, 1, a.project.uuidString)
                    bindText(upsert, 2, a.session.uuidString)
                    bindText(upsert, 3, a.agent)
                    sqlite3_bind_double(upsert, 4, a.firstSeen.timeIntervalSince1970)
                    sqlite3_bind_double(upsert, 5, a.lastSeen.timeIntervalSince1970)
                    sqlite3_bind_int64(upsert, 6, Int64(a.toolCalls))
                    sqlite3_bind_int64(upsert, 7, Int64(a.codeEdits))
                    if let at = a.firstCodeEditAt { sqlite3_bind_double(upsert, 8, at.timeIntervalSince1970) } else { sqlite3_bind_null(upsert, 8) }
                    try step(db, upsert)
                }
            }
            if !nudges.isEmpty {
                let insert = try prepare(db, "INSERT INTO nudges (\(Schema.nudgeColumns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);")
                defer { sqlite3_finalize(insert) }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                for n in nudges {
                    sqlite3_bind_double(insert, 1, n.at.timeIntervalSince1970)
                    bindText(insert, 2, n.project.uuidString)
                    bindText(insert, 3, n.session.uuidString)
                    bindText(insert, 4, n.agent)
                    bindOptText(insert, 5, n.feature)
                    bindText(insert, 6, n.engine)
                    bindText(insert, 7, n.trigger)
                    bindText(insert, 8, String(decoding: try encoder.encode(n.items), as: UTF8.self))
                    bindText(insert, 9, n.excerpt)
                    try step(db, insert)
                }
            }
            for settle in settles { try write(settle, db: db) }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// The terminal's open nudges up to `settle.before` get what its read list held then.
    private func write(_ settle: HomeworkNudgeSettle, db: OpaquePointer) throws {
        let select = try prepare(db, """
            SELECT id, items FROM nudges
            WHERE project = ?1 AND session = ?2 AND at <= ?3 AND read_after IS NULL;
            """)
        defer { sqlite3_finalize(select) }
        bindText(select, 1, settle.project.uuidString)
        bindText(select, 2, settle.session.uuidString)
        sqlite3_bind_double(select, 3, settle.before.timeIntervalSince1970)
        let decoder = JSONDecoder()
        var answers: [(id: Int64, readAfter: [Bool])] = []
        while true {
            let rc = sqlite3_step(select)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
            let items = (try? decoder.decode([HomeworkNudgeRecord.Item].self, from: Data((readText(select, 1) ?? "[]").utf8))) ?? []
            let record = HomeworkNudgeRecord(project: settle.project, session: settle.session, agent: "", feature: nil,
                                             engine: "", trigger: "", items: items, excerpt: "")
            answers.append((sqlite3_column_int64(select, 0), record.readAfter(in: settle.reads)))
        }
        guard !answers.isEmpty else { return }
        let update = try prepare(db, "UPDATE nudges SET read_after = ?1 WHERE id = ?2;")
        defer { sqlite3_finalize(update) }
        let encoder = JSONEncoder()
        for answer in answers {
            bindText(update, 1, String(decoding: try encoder.encode(answer.readAfter), as: UTF8.self))
            sqlite3_bind_int64(update, 2, answer.id)
            try step(db, update)
        }
    }

    // MARK: Reads

    /// A project's nudges from `since` on (all when nil), of one terminal when `session` is set, latest first.
    public func nudges(project: UUID, session: UUID? = nil, since: Date?) throws -> [HomeworkNudgeRecord] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        let s = try prepare(db, """
            SELECT id, \(Schema.nudgeColumns), read_after FROM nudges
            WHERE project = ?1 AND at >= ?2 AND (?3 IS NULL OR session = ?3) ORDER BY at DESC, id DESC;
            """)
        defer { sqlite3_finalize(s) }
        bindText(s, 1, project.uuidString)
        sqlite3_bind_double(s, 2, since?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude)
        bindOptText(s, 3, session?.uuidString)
        let decoder = JSONDecoder()
        var out: [HomeworkNudgeRecord] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
            guard let terminal = readText(s, 3).flatMap(UUID.init(uuidString:)) else { continue }
            let items = (try? decoder.decode([HomeworkNudgeRecord.Item].self, from: Data((readText(s, 8) ?? "[]").utf8))) ?? []
            out.append(HomeworkNudgeRecord(
                id: sqlite3_column_int64(s, 0),
                at: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                project: project, session: terminal, agent: readText(s, 4) ?? "",
                feature: readText(s, 5), engine: readText(s, 6) ?? "", trigger: readText(s, 7) ?? "",
                items: items, excerpt: readText(s, 9) ?? "",
                readAfter: readText(s, 10).flatMap { try? decoder.decode([Bool].self, from: Data($0.utf8)) }
            ))
        }
        return out
    }

    /// A project's events from `since` on (all of them when nil), oldest first.
    public func events(project: UUID, since: Date?) throws -> [KnowledgeUsageEvent] {
        try readEvents(project: project, where: "at >= ?2", bound: since?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude)
    }

    /// A project's `index` events (one per agent launch) before `before`, oldest first.
    func indexEvents(project: UUID, before: Date) throws -> [KnowledgeUsageEvent] {
        try readEvents(project: project, where: "at < ?2 AND kind = 'index'", bound: before.timeIntervalSince1970)
    }

    private func readEvents(project: UUID, where condition: String, bound: Double) throws -> [KnowledgeUsageEvent] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        let s = try prepare(db, "SELECT id, \(Schema.eventColumns) FROM events WHERE project = ?1 AND \(condition) ORDER BY at ASC, id ASC;")
        defer { sqlite3_finalize(s) }
        bindText(s, 1, project.uuidString)
        sqlite3_bind_double(s, 2, bound)
        var out: [KnowledgeUsageEvent] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
            guard let kind = readText(s, 5).flatMap(KnowledgeUsageEvent.Kind.init(rawValue:)),
                  let source = readText(s, 6).flatMap(KnowledgeUsageEvent.Source.init(rawValue:)) else { continue }
            out.append(KnowledgeUsageEvent(
                id: sqlite3_column_int64(s, 0),
                at: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                project: project,
                session: readText(s, 3).flatMap(UUID.init(uuidString:)),
                agent: readText(s, 4) ?? "",
                kind: kind,
                source: source,
                slug: readText(s, 7),
                query: readText(s, 8),
                hits: Self.split(readText(s, 9) ?? ""),
                hitCount: sqlite3_column_type(s, 10) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 10))
            ))
        }
        return out
    }

    /// A project's agent terminals last seen at or after `since` (all of them when nil), latest first.
    public func agents(project: UUID, since: Date?) throws -> [AgentWorkRecord] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        let s = try prepare(db, """
            SELECT session, agent, first_seen, last_seen, tool_calls, code_edits, first_code_edit_at
            FROM agents WHERE project = ?1 AND last_seen >= ?2 ORDER BY last_seen DESC, session ASC;
            """)
        defer { sqlite3_finalize(s) }
        bindText(s, 1, project.uuidString)
        sqlite3_bind_double(s, 2, since?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude)
        var out: [AgentWorkRecord] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
            guard let session = readText(s, 0).flatMap(UUID.init(uuidString:)) else { continue }
            out.append(AgentWorkRecord(
                project: project,
                session: session,
                agent: readText(s, 1) ?? "",
                firstSeen: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
                lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(s, 3)),
                toolCalls: Int(sqlite3_column_int64(s, 4)),
                codeEdits: Int(sqlite3_column_int64(s, 5)),
                firstCodeEditAt: sqlite3_column_type(s, 6) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 6))
            ))
        }
        return out
    }

    // MARK: Plumbing

    /// Hit slugs are stored one per line (a slug is a file name without `.md`).
    private static func joined(_ hits: [String]) -> String {
        hits.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
    }

    private static func split(_ text: String) -> [String] {
        text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func readSchemaVersion() throws -> Int? {
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        var stmt: OpaquePointer?
        // No `schema_meta` table yet: a new file.
        guard sqlite3_prepare_v2(db, "SELECT version FROM schema_meta WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(s, 0))
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw KnowledgeUsageDatabaseError.database(message)
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db)))
        }
        return s
    }

    /// Runs a prepared write once and readies it for the next row.
    private func step(_ db: OpaquePointer, _ s: OpaquePointer) throws {
        let rc = sqlite3_step(s)
        sqlite3_reset(s)
        sqlite3_clear_bindings(s)
        guard rc == SQLITE_DONE else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
    }

    private func exec(sql: String, bind: (OpaquePointer) -> Void) throws {
        guard let db else { throw KnowledgeUsageDatabaseError.database("not open") }
        let s = try prepare(db, sql)
        defer { sqlite3_finalize(s) }
        bind(s)
        guard sqlite3_step(s) == SQLITE_DONE else { throw KnowledgeUsageDatabaseError.database(String(cString: sqlite3_errmsg(db))) }
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bindText(_ s: OpaquePointer, _ index: Int32, _ text: String) {
        sqlite3_bind_text(s, index, text, -1, transient)
    }

    private func bindOptText(_ s: OpaquePointer, _ index: Int32, _ text: String?) {
        if let text { bindText(s, index, text) } else { sqlite3_bind_null(s, index) }
    }

    private func readText(_ s: OpaquePointer, _ column: Int32) -> String? {
        guard let p = sqlite3_column_text(s, column) else { return nil }
        return String(cString: p)
    }

    // MARK: Schema

    enum Schema {
        static let eventColumns = "at, project, session, agent, kind, source, slug, query, hits, hit_count"
        static let nudgeColumns = "at, project, session, agent, feature, engine, set_off_by, items, excerpt"

        /// v2: one row per homework nudge; `items` is a JSON array of `HomeworkNudgeRecord.Item`.
        /// v3: `read_after`, a JSON array of booleans (one per item) once the conversation ended.
        static let nudgeStatements: [String] = [
            """
            CREATE TABLE IF NOT EXISTS nudges (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                at REAL NOT NULL,
                project TEXT NOT NULL,
                session TEXT NOT NULL,
                agent TEXT NOT NULL DEFAULT '',
                feature TEXT,
                engine TEXT NOT NULL DEFAULT '',
                set_off_by TEXT NOT NULL,
                items TEXT NOT NULL DEFAULT '[]',
                excerpt TEXT NOT NULL DEFAULT '',
                read_after TEXT
            );
            """,
            "CREATE INDEX IF NOT EXISTS nudges_project_at ON nudges(project, at);",
        ]

        /// A new row, or the batch added to the terminal's row: counters summed, the first
        /// times kept at their earliest, the name replaced unless the new one is unknown.
        static let agentUpsert = """
            INSERT INTO agents (project, session, agent, first_seen, last_seen, tool_calls, code_edits, first_code_edit_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(project, session) DO UPDATE SET
                agent = CASE WHEN excluded.agent = '' THEN agents.agent ELSE excluded.agent END,
                first_seen = min(agents.first_seen, excluded.first_seen),
                last_seen = max(agents.last_seen, excluded.last_seen),
                tool_calls = agents.tool_calls + excluded.tool_calls,
                code_edits = agents.code_edits + excluded.code_edits,
                first_code_edit_at = CASE
                    WHEN agents.first_code_edit_at IS NULL THEN excluded.first_code_edit_at
                    WHEN excluded.first_code_edit_at IS NULL THEN agents.first_code_edit_at
                    ELSE min(agents.first_code_edit_at, excluded.first_code_edit_at) END;
            """

        static let statements: [String] = [
            """
            CREATE TABLE IF NOT EXISTS schema_meta (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                version INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                at REAL NOT NULL,
                project TEXT NOT NULL,
                session TEXT,
                agent TEXT NOT NULL DEFAULT '',
                kind TEXT NOT NULL,
                source TEXT NOT NULL,
                slug TEXT,
                query TEXT,
                hits TEXT NOT NULL DEFAULT '',
                hit_count INTEGER
            );
            """,
            "CREATE INDEX IF NOT EXISTS events_project_at ON events(project, at);",
            """
            CREATE TABLE IF NOT EXISTS agents (
                project TEXT NOT NULL,
                session TEXT NOT NULL,
                agent TEXT NOT NULL DEFAULT '',
                first_seen REAL NOT NULL,
                last_seen REAL NOT NULL,
                tool_calls INTEGER NOT NULL DEFAULT 0,
                code_edits INTEGER NOT NULL DEFAULT 0,
                first_code_edit_at REAL,
                PRIMARY KEY (project, session)
            );
            """,
            "CREATE INDEX IF NOT EXISTS agents_project_seen ON agents(project, last_seen);",
        ]
    }
}
