import Foundation
import OrchestratorCore
import OrchestratorShared

// `db_inbox_add` and `db_saved_*`: SQL any chat proposes to a project
// (theirs by default, another by `project`). Nothing here runs SQL except
// `db_saved_run`, which only runs read-only saved queries.
extension DatabaseControlHandlers {
    // MARK: db_inbox_add

    @MainActor
    static func inboxAdd(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let projectID = try targetProject(args, ctx, hooks: hooks)
        let title = try required(args, "title")
        let sql = try required(args, "sql")
        var conn: DatabaseConnection?
        if string(args, "connection") != nil {
            conn = try connection(args, ctx, store: store, projectID: projectID)
        }
        let item = InboxItem(
            projectID: projectID,
            connectionID: conn?.id,
            title: title,
            sql: sql,
            note: string(args, "note"),
            parameters: SQLScript.parameters(sql).map { QueryParameter(name: $0) },
            isWrite: !SQLScript.isReadOnly(sql),
            origin: origin(ctx, targetProject: projectID, store: store, hooks: hooks)
        )
        store.addInboxItem(item)
        var out: [String: Any] = [
            "id": item.id.uuidString,
            "project": store.projectName(projectID) ?? projectID.uuidString,
            "is_write": item.isWrite,
            "message": "Filed in the project's Inbox (the Databases tool window). Nothing ran: the operator reads it and runs it by hand, keeps it as a saved query, or discards it.",
        ]
        if let conn { out["connection"] = conn.name }
        return AnyCodable(out)
    }

    // MARK: db_saved_list / db_saved_get

    @MainActor
    static func savedList(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let projectID = try targetProject(req.args ?? [:], ctx, hooks: hooks)
        try requireCheckout(projectID, store: store)
        store.load(projectID: projectID)
        store.reloadSavedQueries(projectID: projectID)
        let list = store.savedQueries[projectID] ?? []
        return AnyCodable([
            "project": store.projectName(projectID) ?? projectID.uuidString,
            "queries": list.map { savedDict($0, includeSQL: false) },
            "count": list.count,
        ] as [String: Any])
    }

    @MainActor
    static func savedGet(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let projectID = try targetProject(args, ctx, hooks: hooks)
        let query = try savedQuery(args, projectID: projectID, store: store)
        var out = savedDict(query, includeSQL: true)
        let presets = store.presets(projectID: projectID, queryID: query.id)
        if !presets.isEmpty {
            out["presets"] = presets.map { p -> [String: Any] in
                ["name": p.name, "values": p.values.mapValues { $0.map { $0 as Any } ?? NSNull() }]
            }
        }
        let versions = store.versions(of: query.id, projectID: projectID)
        if !versions.isEmpty { out["versions"] = versions.count }
        return AnyCodable(out)
    }

    static func savedDict(_ q: SavedQuery, includeSQL: Bool) -> [String: Any] {
        var d: [String: Any] = [
            "id": q.id,
            "name": q.name,
            "file": ".orchestrator/queries/\(q.id).sql",
            "parameters": q.parameters.map { p -> [String: Any] in
                var param: [String: Any] = ["name": p.name]
                if let t = p.type { param["type"] = t }
                return param
            },
            "is_write": !SQLScript.isReadOnly(q.sql),
            "author": q.author.label,
            "updated_at": iso(q.updatedAt),
        ]
        if let f = q.folder { d["folder"] = f }
        if let desc = q.description { d["description"] = desc }
        if let c = q.connectionName { d["connection"] = c }
        if includeSQL { d["sql"] = q.sql }
        return d
    }

    // MARK: db_saved_save / db_saved_delete

    @MainActor
    static func savedSave(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let projectID = try targetProject(args, ctx, hooks: hooks)
        try requireCheckout(projectID, store: store)
        let name = try required(args, "name")
        let sql = try required(args, "sql")
        if string(args, "connection") != nil {
            _ = try connection(args, ctx, store: store, projectID: projectID)
        }
        var existing: SavedQuery?
        if string(args, "id") != nil { existing = try savedQuery(args, projectID: projectID, store: store) }
        let caller = origin(ctx, targetProject: projectID, store: store, hooks: hooks)
        let query = SavedQuery(
            id: existing?.id ?? "",
            name: name,
            folder: args["folder"] == nil ? existing?.folder : string(args, "folder"),
            description: args["description"] == nil ? existing?.description : string(args, "description"),
            connectionName: args["connection"] == nil ? existing?.connectionName : string(args, "connection"),
            sql: sql,
            parameters: existing?.parameters ?? []
        )
        let saved: SavedQuery
        do {
            saved = try store.writeQuery(query, projectID: projectID, author: .agent(name: caller.name, project: caller.projectName))
        } catch {
            throw CommandError(error.localizedDescription)
        }
        var out = savedDict(saved, includeSQL: false)
        out["project"] = store.projectName(projectID) ?? projectID.uuidString
        out["message"] = existing == nil
            ? "Saved. Nothing ran; the operator finds it under Saved queries."
            : "Saved; the previous text is kept as a version the operator can restore."
        return AnyCodable(out)
    }

    @MainActor
    static func savedDelete(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let projectID = try targetProject(args, ctx, hooks: hooks)
        let query = try savedQuery(args, projectID: projectID, store: store)
        let caller = origin(ctx, targetProject: projectID, store: store, hooks: hooks)
        do {
            try store.deleteQuery(query.id, projectID: projectID, author: .agent(name: caller.name, project: caller.projectName))
        } catch {
            throw CommandError(error.localizedDescription)
        }
        return AnyCodable([
            "id": query.id,
            "deleted": true,
            "message": "Deleted; its text is kept as a version, so the operator can restore it.",
        ] as [String: Any])
    }

    // MARK: db_saved_run

    @MainActor
    static func savedRun(_ req: Request, _ ctx: CommandContext, store: DatabaseExplorerStore, hooks: DatabaseHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        let query = try savedQuery(args, projectID: ctx.projectID, store: store)
        var connArgs = args
        if string(args, "connection") == nil, let preferred = query.connectionName { connArgs["connection"] = AnyCodable(preferred) }
        let conn = try connection(connArgs, ctx, store: store)
        guard SQLScript.isReadOnly(query.sql) else {
            throw CommandError("\(query.name) changes data or schema: the operator runs those saved queries. Propose a change with db_inbox_add.")
        }
        let values = try parameterValues(args["values"], for: query)
        let sql = SQLBinding.bind(query.sql, values: values)
        let limit = min(max(intArg(args["limit"]) ?? defaultRowLimit, 1), maxRowLimit)
        let run = try await readOnly(sql, conn, store: store, rowLimit: limit)
        var out = runDict(run)
        out["connection"] = conn.name
        out["query"] = query.id
        out["sent"] = sql
        return AnyCodable(out)
    }

    /// `values` as `{name: text | null}`; every parameter needs one.
    static func parameterValues(_ raw: AnyCodable?, for query: SavedQuery) throws -> [String: String?] {
        var values: [String: String?] = [:]
        if let dict = raw?.dict {
            for (k, v) in dict {
                let key = k.hasPrefix(":") || k.hasPrefix("$") ? String(k.dropFirst()) : k
                switch v {
                case is NSNull: values[key] = .some(nil)
                case let s as String: values[key] = s
                case let b as Bool where type(of: v) == Bool.self: values[key] = b ? "true" : "false"
                case let i as Int: values[key] = String(i)
                case let d as Double: values[key] = String(d)
                default: values[key] = "\(v)"
                }
            }
        } else if raw != nil, !(raw?.value is NSNull) {
            throw CommandError("values must be an object: {\"parameter\": \"value\" | null}")
        }
        let missing = query.parameters.map(\.name).filter { values[$0] == nil }
        if !missing.isEmpty {
            throw CommandError("values missing for \(missing.map { ":\($0)" }.joined(separator: ", ")) (null for SQL NULL)")
        }
        return values
    }

    // MARK: Helpers

    @MainActor
    static func savedQuery(_ args: [String: AnyCodable], projectID: UUID, store: DatabaseExplorerStore) throws -> SavedQuery {
        try requireCheckout(projectID, store: store)
        let id = try required(args, "id")
        let trimmed = id.hasSuffix(".sql") ? String(id.dropLast(4)) : id
        let normalized = trimmed.hasPrefix(".orchestrator/queries/") ? String(trimmed.dropFirst(".orchestrator/queries/".count)) : trimmed
        store.reloadSavedQueries(projectID: projectID)
        guard let query = store.savedQuery(normalized, projectID: projectID) else {
            throw CommandError("no saved query '\(id)' (db_saved_list lists them)")
        }
        return query
    }

    @MainActor
    static func requireCheckout(_ projectID: UUID, store: DatabaseExplorerStore) throws {
        guard store.projectRoot(projectID) != nil else {
            throw CommandError("that project has no checkout on disk, so it has no saved queries")
        }
    }
}

/// Puts values in place of a script's parameters as SQL literals
/// (`SQLLiteral.quote`, NULL for nil), outside strings, identifiers,
/// dollar bodies and comments.
public enum SQLBinding {
    public static func bind(_ sql: String, values: [String: String?]) -> String {
        var out = ""
        SQLScript.scan(sql) { token in
            switch token {
            case .parameter(let p):
                let name = String(p.dropFirst())
                if let value = values[name] {
                    out += value.map(SQLLiteral.quote) ?? "NULL"
                } else {
                    out += p
                }
            case .semicolon: out += ";"
            case .text(let t), .quoted(let t), .comment(let t), .word(let t): out += t
            }
        }
        return out
    }
}
