import Foundation
import MCP
import OrchestratorShared

/// `db_*` — the Databases tool window as every Orchestrator agent sees it. The
/// app answers over the control socket (`DatabaseControlHandlers` in
/// `OrchestratorDatabases`); this file is the MCP surface: the tool
/// descriptions, and a relay that forwards the arguments as they are plus
/// the caller's `session_id`. The findings tools (`db_findings`,
/// `db_capture_*`) live in their own file.
enum DatabaseTools {
    static let names: Set<String> = [
        "db_connections", "db_connection_add", "db_schema", "db_query", "db_explain", "db_execute", "db_console_insert", "db_inbox_add",
        "db_saved_list", "db_saved_get", "db_saved_save", "db_saved_delete", "db_saved_run", "db_shape",
    ]

    private static func prop(_ type: String, _ description: String) -> Value {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func schema(_ properties: [String: Value], required: [String] = []) -> Value {
        var s: [String: Value] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { s["required"] = .array(required.map { .string($0) }) }
        return .object(s)
    }

    private static let connection = prop("string", "The connection's name (or id) from db_connections. Optional when the project has only one.")
    private static let project = prop("string", "Target project (name or id). Default: the project you run in. Lets a chat in another project file SQL here.")

    static let catalog: [Tool] = [
        Tool(name: "db_connections",
             description: "The Postgres connections of the project you run in (the Databases tool window): name, environment (local | staging | prod), host / port / database / user (never a password), write_policy (read_only | ask_each_time), agent_access (off | read | read_write), `you_may` (what YOU may do there, in words), status. Call it first. Rules: prod → you only read, deliver changes with db_inbox_add; agent_access off → every db_* call on it is refused; db_execute only where you_may allows writes, and each write waits for the operator's approval.",
             inputSchema: schema([:])),
        Tool(name: "db_connection_add",
             description: "Add a Postgres connection to a project's Databases tool window: where the server is (host / port / database / user, as the server or the SSH bastion sees it), its environment, SSL, an optional SSH tunnel (the bastion, and the path of its private key on this Mac). NEVER authentication: no password, no URL with one — those arguments are refused. The connection is stored awaiting authentication: the operator chooses where its password comes from (Keychain, an env set variable, ~/.pgpass), and every db_* call on it is refused until then. Write policy and agent access take the environment's defaults (prod: read-only, agents read); only the operator changes them. Read the project's scripts / README / .env.example / infra for the values; tell the operator when it's added.",
             inputSchema: schema([
                "project": project,
                "name": prop("string", "A short name, unique in the project (`staging`, `prod-replica`)."),
                "environment": prop("string", "local | staging | prod."),
                "host": prop("string", "The database host. With an SSH tunnel: the host as the bastion sees it (e.g. the RDS endpoint)."),
                "port": prop("number", "Default 5432."),
                "database": prop("string", "Database name."),
                "user": prop("string", "Role to log in as (no password)."),
                "ssl_mode": prop("string", "disable | prefer (default) | require | verify-ca | verify-full."),
                "ssh_tunnel": .object([
                    "type": .string("object"),
                    "description": .string("Reach the database through `ssh -N -L` via a bastion."),
                    "properties": .object([
                        "host": prop("string", "Bastion host or IP."),
                        "port": prop("number", "Default 22."),
                        "user": prop("string", "SSH user (e.g. ec2-user)."),
                        "identity_file": prop("string", "Path of the private key on this Mac (~/.ssh/…); never the key itself."),
                    ]),
                    "required": .array([.string("host")]),
                ]),
                "schemas": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                    "description": .string("Schemas to show in the tree; default every non-system schema.")]),
             ], required: ["name", "environment", "host", "database", "user"])),
        Tool(name: "db_schema",
             description: "A connection's structure (cached introspection; `refresh: true` reads it again). No `table`: every schema's relations (`name (kind, ~rows)`), enum and other types, functions, sequences; `schema` narrows it to one. With `table` (`orders` or `billing.orders`): its columns (type, nullable, default, primary_key, references, comment), indexes (definition, unique, size), foreign keys, `referenced_by`, estimated rows and size.",
             inputSchema: schema([
                "connection": connection,
                "schema": prop("string", "One schema."),
                "table": prop("string", "One table or view, optionally schema-qualified."),
                "refresh": prop("boolean", "Read the structure from the server again (default false)."),
             ])),
        Tool(name: "db_query",
             description: "Run read-only SQL (one or more statements) inside a READ ONLY transaction that is rolled back: the server refuses any write. SQL that changes data or schema is refused before it is sent (use db_execute where allowed, else db_inbox_add). Returns {statements: [{command_tag, columns: [{name, type}], rows (arrays of text, null = SQL NULL), row_count, truncated?}], notices, duration_ms}. `limit` caps rows per statement: default 200, max 2000. Prefer aggregates to dumping rows.",
             inputSchema: schema([
                "connection": connection,
                "sql": prop("string", "Read-only SQL."),
                "limit": prop("number", "Max rows per statement (default 200, max 2000)."),
             ], required: ["sql"])),
        Tool(name: "db_explain",
             description: "EXPLAIN (FORMAT TEXT) one statement and return the plan text. `analyze: true` adds ANALYZE, BUFFERS — it really runs the statement, so it is only allowed for read-only statements (inside a rolled-back read-only transaction). A statement with parameters (`:name`, `$1`) gets a GENERIC_PLAN on PostgreSQL 16+ (no analyze then); on older servers put values in.",
             inputSchema: schema([
                "connection": connection,
                "sql": prop("string", "One statement."),
                "analyze": prop("boolean", "Run it for real timings and buffers (read-only statements only; default false)."),
             ], required: ["sql"])),
        Tool(name: "db_execute",
             description: "Run a write (DML or DDL) on a local or staging connection whose `you_may` allows writes. It is dry-run first (rolled back) and then WAITS for the operator to approve or deny it (up to 15 minutes); approved, it runs in one transaction (all or nothing). Returns {approval_id, status: approved | denied | failed | expired, outcome (command tags + time), operator_note, dry_run}. Refused on prod — deliver prod changes with db_inbox_add. A denial is an answer: don't resend the same write.",
             inputSchema: schema([
                "connection": connection,
                "sql": prop("string", "The write: one or more statements."),
                "reason": prop("string", "Why, in one or two sentences the operator can judge at a glance."),
             ], required: ["sql", "reason"])),
        Tool(name: "db_console_insert",
             description: "Open SQL in a new console tab of the project's Databases tool window, without running it, for the operator to run or edit. Returns {console_id}.",
             inputSchema: schema([
                "connection": prop("string", "The connection the tab runs on (name or id). Default: the only one, or the one the operator has picked."),
                "sql": prop("string", "The SQL to put in the tab."),
                "title": prop("string", "The tab's title (default: From <your terminal>)."),
             ], required: ["sql"])),
        Tool(name: "db_inbox_add",
             description: "File SQL in a project's Inbox (the Databases tool window) for the operator to run by hand: the ONLY way a change reaches a prod database, and how any chat (in any project, via `project`) proposes SQL. Nothing runs. Give a clear `title`, the `connection` it is meant for, and a `note`: what it does, how many rows it should touch, what to check first (a preview SELECT, locks, a maintenance window). Returns {id, is_write}.",
             inputSchema: schema([
                "project": project,
                "connection": prop("string", "The connection it is meant for (name or id) in the target project. Optional."),
                "title": prop("string", "Short title."),
                "sql": prop("string", "The SQL. Use :name parameters for values the operator fills."),
                "note": prop("string", "What it does and what to check before running it."),
             ], required: ["title", "sql"])),
        Tool(name: "db_saved_list",
             description: "A project's saved queries: `.orchestrator/queries/**/*.sql` in its checkout. Returns {queries: [{id, name, folder, description, connection, parameters: [{name, type}], is_write, author, updated_at, file}]}.",
             inputSchema: schema(["project": project])),
        Tool(name: "db_saved_get",
             description: "One saved query by `id` (its path under .orchestrator/queries/ without .sql, e.g. `support/customer-invoices`) or name: everything db_saved_list gives plus `sql`, the operator's `presets` (named parameter values) and how many earlier `versions` are kept.",
             inputSchema: schema(["project": project, "id": prop("string", "Id (path) or name.")], required: ["id"])),
        Tool(name: "db_saved_save",
             description: "Create or update a saved query file in a project (any chat may, via `project`). Without `id` it is new (the file is `<folder>/<name>.sql`, slugged); with `id` it updates that one (a changed name or folder moves the file). Use `:name` parameters for every value. The previous text is always kept as a version the operator can restore; you are recorded as the author. Nothing runs.",
             inputSchema: schema([
                "project": project,
                "id": prop("string", "The query to update (id or name). Omit for a new one."),
                "name": prop("string", "Display name."),
                "folder": prop("string", "Folder in the list (e.g. Support, Seeds, Inbox). Omit for top level."),
                "description": prop("string", "What it answers and when to use it."),
                "connection": prop("string", "The connection it is meant for (name)."),
                "sql": prop("string", "The SQL."),
             ], required: ["name", "sql"])),
        Tool(name: "db_saved_delete",
             description: "Delete a saved query file (its text is kept as a version, so the operator can restore it).",
             inputSchema: schema(["project": project, "id": prop("string", "Id (path) or name.")], required: ["id"])),
        Tool(name: "db_saved_run",
             description: "Run a READ-ONLY saved query of your project with parameter `values` ({\"customer_id\": \"…\", \"since\": null}; null = SQL NULL; every parameter needs one), bound as SQL literals, in a read-only transaction. A saved query that writes is refused: the operator runs those. `connection` defaults to the query's own. Returns db_query's shape plus `sent` (the SQL with the values in).",
             inputSchema: schema([
                "connection": connection,
                "id": prop("string", "Id (path) or name."),
                "values": .object(["type": .string("object"), "description": .string("Parameter values by name (without the colon); null = NULL.")]),
                "limit": prop("number", "Max rows per statement (default 200, max 2000)."),
             ], required: ["id"])),
        Tool(name: "db_shape",
             description: "A database's shape from the planner statistics, without reading rows: per table the estimated rows; per column null_frac, n_distinct (negative = fraction of rows), avg_width, correlation, most_common values + freqs and histogram bounds; per foreign key the fan-out (avg_children_per_parent, parents_with_children). Values of columns that aren't enum / boolean / numeric are MASKED to {length, freq} (histograms keep dates and times): real prod values never leave. Use it on prod to write seed data with prod's proportions. `tables` limits it (names or schema.name).",
             inputSchema: schema([
                "connection": connection,
                "tables": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                   "description": .string("Tables to include (default: all).")]),
             ])),
    ]

    /// An MCP value as the plain JSON value `AnyCodable` carries.
    static func plain(_ v: Value) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(plain)
        case .object(let o): return o.mapValues(plain)
        case .data(_, let d): return d.base64EncodedString()
        }
    }
}

extension MCPServer {
    func databaseTool(_ name: String, args: [String: MCP.Value]) async -> CallTool.Result {
        var cmdArgs: [String: AnyCodable] = args.mapValues { AnyCodable(DatabaseTools.plain($0)) }
        cmdArgs["session_id"] = AnyCodable(sessionID.uuidString)
        return await relay(cmd: name, args: cmdArgs)
    }
}
