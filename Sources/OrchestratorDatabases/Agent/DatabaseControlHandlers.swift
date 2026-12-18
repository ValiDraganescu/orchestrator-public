import Foundation
import OrchestratorCore
import OrchestratorShared

// Control-socket / MCP surface of the Databases tool window. Same seam as
// `SecurityControlHandlers`: built by the app at boot
// (`DatabaseWiring.makeHandlers`), installed on
// `ControlServer.databaseHandlers`, one closure for every `db_*` command.
// The caller's project is the socket's (`CommandContext.projectID`);
// `session_id` (added by `orc mcp`) names the caller's terminal.
//
// The rules (CLAUDE.md, Rules):
// - a connection is addressed by name or id within the project; a single
//   connection is the default;
// - `agent_access = off` → every command naming that connection is refused;
// - prod → agents only read: `db_execute` is refused, the change goes to
//   `db_inbox_add`; local / staging → `db_execute` needs
//   `agentsMayExecuteWrites` and waits for the operator (`requestApproval`);
// - `db_inbox_add` / `db_saved_*` take `project` (name or id) so any chat
//   can file SQL into another project; they never run anything.
//
// Results are JSON with snake_case keys and never carry a password.

/// What the handlers need from the running app (`TerminalStore`). Filled
/// in `DatabaseWiring.makeHandlers`; tests pass closures.
public struct DatabaseHandlerHooks {
    /// The caller terminal's name as the operator sees it (`DB agent`).
    public var callerName: @MainActor (UUID) -> String?
    /// The caller terminal's current directory.
    public var callerCwd: @MainActor (UUID) -> String?
    /// A project by id or, case-insensitively, by name.
    public var findProject: @MainActor (String) -> UUID?
    /// Every project's name, for "no such project" errors.
    public var projectNames: @MainActor () -> [String]

    public init(callerName: @escaping @MainActor (UUID) -> String? = { _ in nil },
                callerCwd: @escaping @MainActor (UUID) -> String? = { _ in nil },
                findProject: @escaping @MainActor (String) -> UUID? = { _ in nil },
                projectNames: @escaping @MainActor () -> [String] = { [] }) {
        self.callerName = callerName
        self.callerCwd = callerCwd
        self.findProject = findProject
        self.projectNames = projectNames
    }
}

public enum DatabaseControlHandlers {
    public typealias Handler = DatabaseCommandHandlers.Handler
    typealias Command = @MainActor (Request, CommandContext, DatabaseExplorerStore, DatabaseHandlerHooks) async throws -> AnyCodable?

    public static let defaultRowLimit = 200
    public static let maxRowLimit = 2000
    /// How long `db_execute` waits for the operator.
    public static let approvalTimeout: TimeInterval = 900

    static let commands: [String: Command] = [
        "db_connections": connections,
        "db_connection_add": connectionAdd,
        "db_schema": schema,
        "db_query": query,
        "db_explain": explain,
        "db_execute": executeWrite,
        "db_console_insert": consoleInsert,
        "db_inbox_add": inboxAdd,
        "db_saved_list": savedList,
        "db_saved_get": savedGet,
        "db_saved_save": savedSave,
        "db_saved_delete": savedDelete,
        "db_saved_run": savedRun,
        "db_shape": shape,
    ]

    public static var commandNames: Set<String> { Set(commands.keys) }

    /// `extra`: commands another area implements (the findings ones),
    /// dispatched through the same closure.
    public static func make(store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks,
                            extra: [String: Handler] = [:]) -> DatabaseCommandHandlers {
        let table = commands
        return DatabaseCommandHandlers(commands: Set(table.keys).union(extra.keys)) { req, ctx in
            if let command = table[req.cmd] { return try await command(req, ctx, store, hooks) }
            if let other = extra[req.cmd] { return try await other(req, ctx) }
            throw CommandError("unknown command \(req.cmd)")
        }
    }

    // MARK: db_connections

    @MainActor
    static func connections(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let all = store.connections(of: ctx.projectID)
        var out: [String: Any] = [
            "project_id": ctx.projectID.uuidString,
            "connections": all.map { connectionDict($0, store: store) },
            "count": all.count,
        ]
        if all.count == 1 { out["default"] = all[0].name }
        if all.isEmpty {
            out["message"] = "This project has no database connections. Add one with db_connection_add (the operator then sets up its authentication), or the operator adds it in the Databases tool window."
        }
        return AnyCodable(out)
    }

    @MainActor
    static func connectionDict(_ c: DatabaseConnection, store: DatabaseExplorerStore) -> [String: Any] {
        var d: [String: Any] = [
            "id": c.id.uuidString,
            "name": c.name,
            "environment": c.environment.rawValue,
            "host": c.host,
            "port": c.port,
            "database": c.database,
            "user": c.user,
            "write_policy": c.writes == .readOnly ? "read_only" : "ask_each_time",
            "agent_access": c.agentAccess == .readWrite ? "read_write" : c.agentAccess.rawValue,
            "you_may": youMay(c),
            "status": statusText(store.status[c.id]),
        ]
        if !c.schemas.isEmpty { d["schemas"] = c.schemas }
        if let t = c.sshTunnel {
            var tunnel: [String: Any] = ["host": t.host, "port": t.port]
            if let user = t.user { tunnel["user"] = user }
            if let key = t.identityFile { tunnel["identity_file"] = key }
            d["ssh_tunnel"] = tunnel
        }
        if let origin = c.awaitingAuthentication {
            d["awaiting_authentication"] = true
            d["added_by"] = origin.name
        }
        if case .connected(let version) = store.status[c.id] { d["server_version"] = version }
        return d
    }

    /// What an agent may do on the connection, in words it can act on.
    static func youMay(_ c: DatabaseConnection) -> String {
        if c.awaitingAuthentication != nil {
            return "nothing yet: it waits for the operator to set up its authentication in the Databases tool window"
        }
        if !c.agentsMayRead { return "nothing: agent access is off (the operator can turn it on in the connection's settings)" }
        if c.agentsMayExecuteWrites {
            return "read (db_query, db_schema, db_explain, db_shape, db_saved_run) and write with db_execute — each write is dry-run and waits for the operator's approval"
        }
        if c.environment == .prod {
            return "read only (prod): deliver any change with db_inbox_add for the operator to run"
        }
        if c.writes == .readOnly {
            return "read only (the connection refuses writes): deliver changes with db_inbox_add"
        }
        return "read only (agent access is read): deliver changes with db_inbox_add, or ask the operator for read + write access"
    }

    static func statusText(_ s: ConnectionStatus?) -> String {
        switch s {
        case nil, .disconnected?: return "disconnected"
        case .connecting?: return "connecting"
        case .connected?: return "connected"
        case .failed(let message)?: return "failed: \(message)"
        }
    }

    // MARK: db_schema

    @MainActor
    static func schema(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let conn = try readableConnection(args, ctx, store: store)
        if store.schemas[conn.id] == nil || args["refresh"]?.bool == true { await store.refreshSchema(conn.id) }
        guard let snapshot = store.schemas[conn.id] else {
            throw CommandError("could not read the schema of \(conn.name): \(store.schemaErrors[conn.id] ?? "no answer")")
        }
        var schemaName = string(args, "schema")
        var tableName = string(args, "table")
        if let t = tableName, schemaName == nil, let dot = t.firstIndex(of: "."), !t.hasPrefix("\"") {
            schemaName = String(t[..<dot])
            tableName = String(t[t.index(after: dot)...])
        }
        var out: [String: Any] = [
            "connection": conn.name,
            "server_version": snapshot.serverVersion,
            "taken_at": iso(snapshot.takenAt),
        ]
        if let tableName {
            let candidates = snapshot.schemas
                .filter { schemaName == nil || $0.name == schemaName }
                .flatMap(\.relations)
                .filter { $0.name == tableName || $0.name.caseInsensitiveCompare(tableName) == .orderedSame }
            guard let relation = candidates.first(where: { $0.name == tableName }) ?? candidates.first else {
                throw CommandError("no table or view \(schemaName.map { "\($0)." } ?? "")\(tableName) in \(conn.name) (db_schema without `table` lists them)")
            }
            if candidates.count > 1, schemaName == nil {
                out["note"] = "\(tableName) exists in several schemas (\(candidates.map(\.schema).joined(separator: ", "))): showing \(relation.schema); pass `schema` for another"
            }
            out["table"] = relationDict(relation, snapshot: snapshot)
            return AnyCodable(out)
        }
        let schemas = snapshot.schemas.filter { schemaName == nil || $0.name == schemaName }
        if let schemaName, schemas.isEmpty {
            throw CommandError("no schema \(schemaName) in \(conn.name) (schemas: \(snapshot.schemas.map(\.name).joined(separator: ", ")))")
        }
        out["schemas"] = schemas.map { s -> [String: Any] in
            var d: [String: Any] = [
                "name": s.name,
                // Compact: `name (kind, ~rows)`; db_schema with `table` has the detail.
                "relations": s.relations.map { r in
                    var label = "\(r.name) (\(r.kind.rawValue)"
                    if let rows = r.estimatedRows, rows >= 0 { label += ", ~\(rows) rows" }
                    return label + ")"
                },
            ]
            if !s.types.isEmpty {
                d["types"] = s.types.map { t in
                    t.enumLabels.isEmpty ? "\(t.name) (\(t.kind))" : "\(t.name) (enum: \(t.enumLabels.joined(separator: ", ")))"
                }
            }
            if !s.functions.isEmpty { d["functions"] = s.functions.map { "\($0.name)(\($0.arguments)) → \($0.returns)" } }
            if !s.sequences.isEmpty { d["sequences"] = s.sequences }
            return d
        }
        return AnyCodable(out)
    }

    static func relationDict(_ r: RelationInfo, snapshot: SchemaSnapshot) -> [String: Any] {
        var d: [String: Any] = [
            "schema": r.schema,
            "name": r.name,
            "kind": r.kind.rawValue,
            "columns": r.columns.sorted { $0.position < $1.position }.map { c -> [String: Any] in
                var col: [String: Any] = ["name": c.name, "type": c.type, "nullable": c.nullable]
                if let def = c.defaultExpression { col["default"] = def }
                if c.isPrimaryKey { col["primary_key"] = true }
                if let ref = c.references { col["references"] = ref }
                if let comment = c.comment { col["comment"] = comment }
                return col
            },
            "indexes": r.indexes.map { i -> [String: Any] in
                var idx: [String: Any] = ["name": i.name, "definition": i.definition, "unique": i.isUnique, "primary": i.isPrimary]
                if let size = i.sizeBytes { idx["size_bytes"] = size }
                return idx
            },
            "foreign_keys": r.foreignKeys.map { fk -> [String: Any] in
                ["name": fk.name, "columns": fk.columns, "references": "\(fk.referencedSchema).\(fk.referencedTable)",
                 "referenced_columns": fk.referencedColumns, "on_delete": fk.onDelete]
            },
        ]
        let referencedBy = snapshot.schemas.flatMap(\.relations).flatMap { other in
            other.foreignKeys
                .filter { $0.referencedSchema == r.schema && $0.referencedTable == r.name }
                .map { "\(other.schema).\(other.name)(\($0.columns.joined(separator: ", ")))" }
        }
        if !referencedBy.isEmpty { d["referenced_by"] = referencedBy }
        if let rows = r.estimatedRows, rows >= 0 { d["estimated_rows"] = rows }
        if let size = r.sizeBytes { d["size_bytes"] = size }
        if let comment = r.comment { d["comment"] = comment }
        return d
    }

    // MARK: db_query

    @MainActor
    static func query(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let conn = try readableConnection(args, ctx, store: store)
        let sql = try required(args, "sql")
        guard SQLScript.isReadOnly(sql) else {
            throw CommandError(writeRefusal(conn, tool: "db_query"))
        }
        let limit = min(max(intArg(args["limit"]) ?? defaultRowLimit, 1), maxRowLimit)
        let run = try await readOnly(sql, conn, store: store, rowLimit: limit)
        var out = runDict(run)
        out["connection"] = conn.name
        out["row_limit"] = limit
        return AnyCodable(out)
    }

    /// Why a write can't go through a read tool, and where it goes instead.
    static func writeRefusal(_ conn: DatabaseConnection, tool: String) -> String {
        if conn.agentsMayExecuteWrites {
            return "\(tool) only reads, and this SQL changes data or schema. Use db_execute (with a reason; the operator approves it) or db_inbox_add."
        }
        return "\(tool) only reads, and this SQL changes data or schema. Agents can't write on \(conn.name) (\(youMay(conn))): deliver it with db_inbox_add, with a note saying what to check first."
    }

    @MainActor
    static func readOnly(_ sql: String, _ conn: DatabaseConnection, store: DatabaseExplorerStore, rowLimit: Int?) async throws -> QueryRun {
        do {
            return try await store.executeReadOnly(sql, on: conn.id, role: .background, rowLimit: rowLimit)
        } catch let failure as ScriptFailure {
            throw CommandError(failure.error.errorDescription ?? failure.error.message)
        } catch {
            throw CommandError("\(conn.name): \(error.localizedDescription)")
        }
    }

    static func runDict(_ run: QueryRun) -> [String: Any] {
        var out: [String: Any] = [
            "statements": run.statements.map { s -> [String: Any] in
                var d: [String: Any] = [
                    "command_tag": s.commandTag,
                    "columns": s.columns.map { c -> [String: Any] in
                        var col: [String: Any] = ["name": c.name]
                        if let type = c.typeName { col["type"] = type }
                        return col
                    },
                    "rows": s.rows.map { row in row.map { $0.map { $0 as Any } ?? NSNull() } },
                    "row_count": s.rows.count,
                ]
                if s.truncated { d["truncated"] = true }
                return d
            },
            "duration_ms": Int((run.duration * 1000).rounded()),
        ]
        if !run.notices.isEmpty { out["notices"] = run.notices.map(noticeText) }
        return out
    }

    static func noticeText(_ n: ServerNotice) -> String {
        var text = "\(n.severity): \(n.message)"
        if let detail = n.detail { text += " — \(detail)" }
        if let hint = n.hint { text += " (hint: \(hint))" }
        return text
    }

    // MARK: db_explain

    @MainActor
    static func explain(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let conn = try readableConnection(args, ctx, store: store)
        let raw = try required(args, "sql")
        let statements = SQLScript.split(raw)
        guard statements.count == 1, var sql = statements.first else {
            throw CommandError("db_explain takes one statement (got \(SQLScript.split(raw).count))")
        }
        let analyze = args["analyze"]?.bool ?? false
        if analyze && !SQLScript.isReadOnly(sql) {
            throw CommandError("analyze runs the statement, and this one writes: explain it without analyze (the plan alone runs nothing)")
        }
        var options = ["FORMAT TEXT"]
        if analyze { options += ["ANALYZE", "BUFFERS"] }
        if !SQLScript.parameters(sql).isEmpty {
            let version: Int
            do {
                version = try await store.session(conn.id, role: .background).serverVersionNumber
            } catch {
                throw CommandError("\(conn.name): \(error.localizedDescription)")
            }
            guard version >= 160000 else {
                throw CommandError("the statement has parameters and \(conn.name) is older than PostgreSQL 16 (no GENERIC_PLAN): put values in place of the parameters")
            }
            guard !analyze else {
                throw CommandError("analyze needs values: put them in place of the parameters (a generic plan can't be analyzed)")
            }
            options.append("GENERIC_PLAN")
            sql = SQLScript.numbered(sql).sql
        }
        let run = try await readOnly("EXPLAIN (\(options.joined(separator: ", "))) \(sql)", conn, store: store, rowLimit: nil)
        let plan = run.statements.last?.rows.compactMap { $0.first ?? nil }.joined(separator: "\n") ?? ""
        var out: [String: Any] = ["connection": conn.name, "plan": plan, "options": options]
        if analyze { out["note"] = "ANALYZE ran the statement (read-only transaction, rolled back)" }
        if !run.notices.isEmpty { out["notices"] = run.notices.map(noticeText) }
        return AnyCodable(out)
    }

    // MARK: db_execute

    @MainActor
    static func executeWrite(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let conn = try connection(args, ctx, store: store)
        if conn.environment == .prod {
            throw CommandError("\(conn.name) is prod: agents never write there. Deliver it with db_inbox_add instead (the operator runs it), with a note saying what it does and what to check first.")
        }
        guard conn.agentsMayExecuteWrites else {
            throw CommandError("db_execute isn't allowed on \(conn.name): \(youMay(conn)).")
        }
        let sql = try required(args, "sql")
        let reason = try required(args, "reason")
        let approval = await store.requestApproval(connectionID: conn.id, sql: sql, reason: reason,
                                                   origin: origin(ctx, targetProject: ctx.projectID, store: store, hooks: hooks),
                                                   timeout: approvalTimeout)
        var out: [String: Any] = [
            "approval_id": approval.id.uuidString,
            "connection": conn.name,
            "status": approval.status.rawValue,
        ]
        if let outcome = approval.outcome { out["outcome"] = outcome }
        if let note = approval.note { out["operator_note"] = note }
        if let dry = approval.dryRun {
            var d: [String: Any] = ["statements": dry.statements.map { s -> [String: Any] in
                var st: [String: Any] = ["command_tag": s.commandTag]
                if let n = s.affectedRows { st["affected_rows"] = n }
                return st
            }]
            if let e = dry.error { d["error"] = e }
            out["dry_run"] = d
        }
        switch approval.status {
        case .approved: out["message"] = "The operator approved it and it ran in one transaction."
        case .denied: out["message"] = "The operator denied it; nothing ran." + (approval.note.map { " Their note: \($0)" } ?? "")
        case .failed: out["message"] = "It did not run to the end (rolled back): \(approval.outcome ?? "unknown error")."
        case .expired: out["message"] = "No decision in time; nothing ran. Ask the operator before trying again."
        case .pending: out["message"] = "Still pending."
        }
        return AnyCodable(out)
    }

    // MARK: db_console_insert

    @MainActor
    static func consoleInsert(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let sql = try required(args, "sql")
        let workspace = store.workspace(for: ctx.projectID)
        var conn: DatabaseConnection?
        if string(args, "connection") != nil || store.connections(of: ctx.projectID).count == 1 {
            conn = try connection(args, ctx, store: store)
        } else if let picked = workspace.selectedConnectionID {
            conn = store.connection(picked)
        }
        if let conn, !conn.agentsMayRead {
            throw CommandError(accessOff(conn))
        }
        let caller = ctx.sessionID.flatMap { hooks.callerName($0) }
        let title = string(args, "title") ?? caller.map { "From \($0)" } ?? "From an agent"
        let tab = ConsoleTab(title: title, connectionID: conn?.id, sql: sql)
        workspace.consoles.append(tab)
        workspace.selectedConsoleID = tab.id
        if let conn { workspace.selectedConnectionID = conn.id }
        workspace.page = .console
        var out: [String: Any] = [
            "console_id": tab.id.uuidString,
            "title": title,
            "message": "Opened a console tab in the Databases tool window with the SQL; nothing ran. The operator runs it.",
        ]
        if let conn { out["connection"] = conn.name }
        return AnyCodable(out)
    }

    // MARK: Resolution

    /// The connection the args name (`connection`: name or id), else the
    /// project's only one. Refused when agent access is off.
    @MainActor
    static func connection(_ args: [String: AnyCodable], _ ctx: CommandContext, store: DatabaseExplorerStore,
                           projectID: UUID? = nil) throws -> DatabaseConnection {
        let pid = projectID ?? ctx.projectID
        let name = string(args, "connection")
        let all = store.connections(of: pid)
        guard let conn = store.connection(named: name, projectID: pid) else {
            if all.isEmpty { throw CommandError("this project has no database connections (the operator adds them in the Databases tool window)") }
            let names = all.map { "\($0.name) (\($0.environment.rawValue))" }.joined(separator: ", ")
            if let name { throw CommandError("no connection '\(name)' in this project (connections: \(names))") }
            throw CommandError("connection required: the project has several (\(names))")
        }
        guard conn.agentsMayRead else { throw CommandError(accessOff(conn)) }
        if conn.awaitingAuthentication != nil { throw CommandError(awaitingAuthentication(conn)) }
        return conn
    }

    static func awaitingAuthentication(_ conn: DatabaseConnection) -> String {
        "\(conn.name) waits for the operator to set up its authentication (the Databases tool window ▸ Edit…). Nothing connects through it until then; ask the operator, don't look for the password."
    }

    @MainActor
    static func readableConnection(_ args: [String: AnyCodable], _ ctx: CommandContext, store: DatabaseExplorerStore) throws -> DatabaseConnection {
        try connection(args, ctx, store: store)
    }

    static func accessOff(_ conn: DatabaseConnection) -> String {
        "agent access is off for \(conn.name): agents may not use it. The operator can turn it on in the connection's settings (the Databases tool window)."
    }

    /// The target project of a proposal: `project` (name or id), else the
    /// caller's.
    @MainActor
    static func targetProject(_ args: [String: AnyCodable], _ ctx: CommandContext, hooks: DatabaseHandlerHooks) throws -> UUID {
        guard let given = string(args, "project") else { return ctx.projectID }
        if let id = UUID(uuidString: given), id == ctx.projectID { return id }
        guard let id = hooks.findProject(given) else {
            let names = hooks.projectNames()
            throw CommandError("no project '\(given)'" + (names.isEmpty ? "" : " (projects: \(names.joined(separator: ", ")))"))
        }
        return id
    }

    /// The calling chat, for the Inbox / approval label. `projectName` only
    /// when it runs in another project than the target.
    @MainActor
    static func origin(_ ctx: CommandContext, targetProject: UUID, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) -> AgentOrigin {
        let name = ctx.sessionID.flatMap { hooks.callerName($0) } ?? "an agent"
        let project = targetProject == ctx.projectID ? nil : (store.projectName(ctx.projectID) ?? "another project")
        return AgentOrigin(sessionID: ctx.sessionID, name: name, projectName: project)
    }

    // MARK: Args

    static func string(_ args: [String: AnyCodable], _ key: String) -> String? {
        guard let s = args[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    static func required(_ args: [String: AnyCodable], _ key: String) throws -> String {
        guard let s = string(args, key) else { throw CommandError("\(key) required") }
        return s
    }

    static func intArg(_ v: AnyCodable?) -> Int? {
        guard let v else { return nil }
        if let i = v.int { return i }
        if let d = v.double { return Int(d) }
        if let s = v.string { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
