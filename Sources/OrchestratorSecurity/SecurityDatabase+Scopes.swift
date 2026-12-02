import Foundation
import SQLite3

// The project- and Mac-scoped tables of `security.sqlite`: inventory,
// findings, field reports, alerts sent, watchlist (spec §5). A scope is
// stored as `(project_id, checkout_path)`; This Mac is `("mac", "")`.

extension SecurityDatabase {
    static func scopeColumns(_ scope: InventoryScope) -> (projectID: String, checkoutPath: String) {
        switch scope {
        case .checkout(let id, let path): return (id.uuidString, path)
        case .thisMac: return ("mac", "")
        }
    }

    static func scope(projectID: String, checkoutPath: String) -> InventoryScope? {
        if projectID == "mac" { return .thisMac }
        guard let id = UUID(uuidString: projectID) else { return nil }
        return .checkout(projectID: id, checkoutPath: checkoutPath)
    }

    // MARK: Inventory

    /// Replace one source's rows (one lockfile, one image, the Nix profile)
    /// in one scope. Passing an empty list clears that source, for a
    /// lockfile that disappeared.
    public func replaceInventory(scope: InventoryScope, source: String, items: [InventoryItem], scannedAt: Date = Date()) throws {
        let (pid, path) = Self.scopeColumns(scope)
        try transaction {
            try exec("DELETE FROM inventory WHERE project_id = ?1 AND checkout_path = ?2 AND lockfile = ?3;") { st in
                bindText(st, 1, pid)
                bindText(st, 2, path)
                bindText(st, 3, source)
            }
            for item in items {
                try exec("""
                    INSERT INTO inventory (\(Schema.inventoryColumns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                    ON CONFLICT(project_id, checkout_path, lockfile, ecosystem, name, version) DO UPDATE SET
                        direct = excluded.direct, dep_path = excluded.dep_path, scanned_at = excluded.scanned_at;
                    """) { st in
                    bindText(st, 1, pid)
                    bindText(st, 2, path)
                    bindText(st, 3, source)
                    bindText(st, 4, item.ecosystem.rawValue)
                    bindText(st, 5, item.name)
                    bindText(st, 6, item.version)
                    sqlite3_bind_int(st, 7, item.direct ? 1 : 0)
                    bindOptText(st, 8, item.depPath)
                    sqlite3_bind_double(st, 9, scannedAt.timeIntervalSince1970)
                }
            }
        }
    }

    /// Every row of every source in one scope.
    public func inventory(scope: InventoryScope) -> [InventoryItem] {
        let (pid, path) = Self.scopeColumns(scope)
        return query("SELECT \(Schema.inventoryColumns) FROM inventory WHERE project_id = ?1 AND checkout_path = ?2 ORDER BY lockfile, ecosystem, name, version;",
                     bind: { st in bindText(st, 1, pid); bindText(st, 2, path) }, read: readInventoryItem)
    }

    /// Every scope's rows (the matcher's fast path).
    public func allInventory() -> [InventoryItem] {
        query("SELECT \(Schema.inventoryColumns) FROM inventory ORDER BY project_id, checkout_path, lockfile, ecosystem, name, version;",
              bind: { _ in }, read: readInventoryItem)
    }

    /// The scopes that have inventory rows.
    public func inventoryScopes() -> [InventoryScope] {
        query("SELECT DISTINCT project_id, checkout_path FROM inventory ORDER BY project_id, checkout_path;", bind: { _ in }) { st in
            Self.scope(projectID: readText(st, 0) ?? "", checkoutPath: readText(st, 1) ?? "")
        }
    }

    /// Drop every row of a scope (a worktree that was removed).
    public func deleteInventory(scope: InventoryScope) throws {
        let (pid, path) = Self.scopeColumns(scope)
        try transaction {
            try exec("DELETE FROM inventory WHERE project_id = ?1 AND checkout_path = ?2;") { st in
                bindText(st, 1, pid)
                bindText(st, 2, path)
            }
        }
    }

    // MARK: Findings

    /// Insert, or refresh a row the matcher saw again. On a re-upsert the
    /// user's fields stay (`status`, `agentSessionID`, `ignoreReason`,
    /// `reviewAt`) and so do `firstSeenAt` and `closedAt`; the match fields
    /// (`fixed`, `fixSource`, `possible`, `depPath`, `direct`, `source`,
    /// `cveID`) and `lastSeenAt` take the new values.
    public func upsertFinding(_ f: Finding) throws {
        let (pid, path) = Self.scopeColumns(f.scope)
        try transaction {
            try exec("""
                INSERT INTO findings (\(Schema.findingColumns))
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22, ?23)
                ON CONFLICT(id) DO UPDATE SET
                    cve_id = COALESCE(excluded.cve_id, findings.cve_id), source = excluded.source, dep_path = excluded.dep_path,
                    direct = excluded.direct, possible = excluded.possible, fixed = excluded.fixed, fix_source = excluded.fix_source,
                    last_seen_at = excluded.last_seen_at;
                """) { st in
                bindText(st, 1, f.id)
                bindText(st, 2, pid)
                bindText(st, 3, path)
                bindText(st, 4, f.vulnID)
                bindOptText(st, 5, f.cveID)
                bindText(st, 6, f.ecosystem.rawValue)
                bindText(st, 7, f.package)
                bindText(st, 8, f.installed)
                bindText(st, 9, f.source)
                bindOptText(st, 10, f.depPath)
                sqlite3_bind_int(st, 11, f.direct ? 1 : 0)
                sqlite3_bind_int(st, 12, f.possible ? 1 : 0)
                bindOptText(st, 13, f.fixed)
                bindText(st, 14, f.fixSource.rawValue)
                bindText(st, 15, f.status.rawValue)
                bindOptText(st, 16, f.agentSessionID?.uuidString)
                bindOptText(st, 17, f.ignoreReason)
                bindOptDate(st, 18, f.reviewAt)
                sqlite3_bind_double(st, 19, f.firstSeenAt.timeIntervalSince1970)
                sqlite3_bind_double(st, 20, f.lastSeenAt.timeIntervalSince1970)
                bindOptDate(st, 21, f.closedAt)
                bindOptText(st, 22, f.mitigation)
                bindOptText(st, 23, f.prURL)
            }
        }
    }

    public func finding(id: String) -> Finding? {
        query("SELECT \(Schema.findingColumns) FROM findings WHERE id = ?1;", bind: { st in bindText(st, 1, id) }, read: readFinding).first
    }

    /// A project's findings across all its checkouts, newest first.
    public func findings(projectID: UUID, status: FindingStatus? = nil) -> [Finding] {
        var sql = "SELECT \(Schema.findingColumns) FROM findings WHERE project_id = ?1"
        if status != nil { sql += " AND status = ?2" }
        sql += " ORDER BY first_seen_at DESC, id;"
        return query(sql, bind: { st in
            bindText(st, 1, projectID.uuidString)
            if let status { bindText(st, 2, status.rawValue) }
        }, read: readFinding)
    }

    public func findings(scope: InventoryScope, status: FindingStatus? = nil) -> [Finding] {
        let (pid, path) = Self.scopeColumns(scope)
        var sql = "SELECT \(Schema.findingColumns) FROM findings WHERE project_id = ?1 AND checkout_path = ?2"
        if status != nil { sql += " AND status = ?3" }
        sql += " ORDER BY first_seen_at DESC, id;"
        return query(sql, bind: { st in
            bindText(st, 1, pid)
            bindText(st, 2, path)
            if let status { bindText(st, 3, status.rawValue) }
        }, read: readFinding)
    }

    /// Every scope's findings with the given status (nil = all).
    public func findings(status: FindingStatus?) -> [Finding] {
        var sql = "SELECT \(Schema.findingColumns) FROM findings"
        if status != nil { sql += " WHERE status = ?1" }
        sql += " ORDER BY first_seen_at DESC, id;"
        return query(sql, bind: { st in if let status { bindText(st, 1, status.rawValue) } }, read: readFinding)
    }

    public func setFindingStatus(id: String, status: FindingStatus) throws {
        try transaction {
            try exec("UPDATE findings SET status = ?2 WHERE id = ?1;") { st in
                bindText(st, 1, id)
                bindText(st, 2, status.rawValue)
            }
        }
    }

    /// `fixing` with the agent's session; nil clears the session (and the
    /// pull request) and sets the finding back to `open`.
    public func setFindingAgent(id: String, sessionID: UUID?) throws {
        try transaction {
            let sql = sessionID == nil
                ? "UPDATE findings SET agent_session = ?2, status = ?3, pr_url = NULL WHERE id = ?1;"
                : "UPDATE findings SET agent_session = ?2, status = ?3 WHERE id = ?1;"
            try exec(sql) { st in
                bindText(st, 1, id)
                bindOptText(st, 2, sessionID?.uuidString)
                bindText(st, 3, (sessionID == nil ? FindingStatus.open : .fixing).rawValue)
            }
        }
    }

    /// The fix agent opened a pull request into the main branch: the
    /// finding stays `fixing` (main still has the version) with its link,
    /// until a scan of main closes it or the pull request is closed.
    public func setFindingPR(id: String, url: String) throws {
        try transaction {
            try exec("UPDATE findings SET status = 'fixing', pr_url = ?2 WHERE id = ?1;") { st in
                bindText(st, 1, id)
                bindText(st, 2, url)
            }
        }
    }

    /// Drop a scope's findings outright (a worktree: worktrees have no
    /// report of their own any more, only a branch delta in memory).
    public func deleteFindings(scope: InventoryScope) throws {
        let (pid, path) = Self.scopeColumns(scope)
        try transaction {
            try exec("DELETE FROM findings WHERE project_id = ?1 AND checkout_path = ?2;") { st in
                bindText(st, 1, pid)
                bindText(st, 2, path)
            }
        }
    }

    /// The `Matcher.revision` the stored findings were last re-checked
    /// against (0: never).
    public func recheckedMatcherRevision() -> Int {
        query("SELECT rechecked_revision FROM matcher_meta WHERE id = 1;", bind: { _ in }, read: { st in Int(sqlite3_column_int(st, 0)) }).first ?? 0
    }

    public func setRecheckedMatcherRevision(_ revision: Int) throws {
        try exec("INSERT INTO matcher_meta (id, rechecked_revision) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET rechecked_revision = excluded.rechecked_revision;") { st in
            sqlite3_bind_int(st, 1, Int32(revision))
        }
    }

    public func ignoreFinding(id: String, reason: String, reviewAt: Date?) throws {
        try transaction {
            try exec("UPDATE findings SET status = 'ignored', ignore_reason = ?2, review_at = ?3 WHERE id = ?1;") { st in
                bindText(st, 1, id)
                bindText(st, 2, reason)
                bindOptDate(st, 3, reviewAt)
            }
        }
    }

    /// The checkout's mitigations file names the finding: `mitigated` with
    /// the note; any agent link goes (the agent's work is the entry).
    public func mitigateFinding(id: String, note: String) throws {
        try transaction {
            try exec("UPDATE findings SET status = 'mitigated', mitigation = ?2, agent_session = NULL WHERE id = ?1;") { st in
                bindText(st, 1, id)
                bindText(st, 2, note)
            }
        }
    }

    /// The entry went (or the version moved): back to `open`, note cleared.
    public func reopenFinding(id: String) throws {
        try transaction {
            try exec("UPDATE findings SET status = 'open', mitigation = NULL WHERE id = ?1;") { st in
                bindText(st, 1, id)
            }
        }
    }

    /// A rescan no longer matches: `fixed` with `closed_at`.
    public func closeFinding(id: String, at date: Date = Date()) throws {
        try transaction {
            try exec("UPDATE findings SET status = 'fixed', closed_at = ?2, agent_session = NULL WHERE id = ?1;") { st in
                bindText(st, 1, id)
                sqlite3_bind_double(st, 2, date.timeIntervalSince1970)
            }
        }
    }

    // MARK: Field reports

    public func putFieldReport(_ r: FieldReport) throws {
        try transaction {
            try exec("""
                INSERT INTO field_reports (\(Schema.fieldReportColumns)) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                ON CONFLICT(cve_id) DO UPDATE SET created_at = excluded.created_at, effort = excluded.effort, cost_usd = excluded.cost_usd,
                    duration_ms = excluded.duration_ms, x_posts = excluded.x_posts, report_json = excluded.report_json, text = excluded.text,
                    grok_session_id = excluded.grok_session_id, run_folder = excluded.run_folder, record_updated_at = excluded.record_updated_at;
                """) { st in
                bindText(st, 1, r.cveID)
                sqlite3_bind_double(st, 2, r.createdAt.timeIntervalSince1970)
                bindText(st, 3, r.effort)
                if let c = r.costUSD { sqlite3_bind_double(st, 4, c) } else { sqlite3_bind_null(st, 4) }
                if let d = r.durationMS { sqlite3_bind_int64(st, 5, Int64(d)) } else { sqlite3_bind_null(st, 5) }
                sqlite3_bind_int(st, 6, Int32(r.xPostCount))
                bindOptText(st, 7, r.structured.map(Self.encodeJSON))
                bindText(st, 8, r.text)
                bindOptText(st, 9, r.grokSessionID)
                bindOptText(st, 10, r.runFolder)
                bindOptDate(st, 11, r.recordUpdatedAt)
            }
            // The ledger (spec §7): one row per run, so a refreshed report
            // still counts what the earlier run cost.
            try exec("INSERT INTO field_report_costs (cve_id, created_at, cost_usd) VALUES (?1, ?2, ?3);") { st in
                bindText(st, 1, r.cveID)
                sqlite3_bind_double(st, 2, r.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(st, 3, r.costUSD ?? 0)
            }
        }
    }

    public func fieldReport(cveID: String) -> FieldReport? {
        query("SELECT \(Schema.fieldReportColumns) FROM field_reports WHERE cve_id = ?1;", bind: { st in bindText(st, 1, cveID) }) { st -> FieldReport? in
            guard let id = readText(st, 0) else { return nil }
            return FieldReport(
                cveID: id,
                createdAt: readOptDate(st, 1) ?? Date(),
                effort: readText(st, 2) ?? "low",
                costUSD: readOptDouble(st, 3),
                durationMS: sqlite3_column_type(st, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(st, 4)),
                xPostCount: Int(sqlite3_column_int(st, 5)),
                structured: readText(st, 6).flatMap { Self.decodeJSON(FieldReport.Structured.self, $0) },
                text: readText(st, 7) ?? "",
                grokSessionID: readText(st, 8),
                runFolder: readText(st, 9),
                recordUpdatedAt: readOptDate(st, 10)
            )
        }.first ?? nil
    }

    /// Sum of `cost_usd` of every run since `date` (the daily budget).
    public func fieldReportCost(since date: Date) -> Double {
        query("SELECT COALESCE(SUM(cost_usd), 0) FROM field_report_costs WHERE created_at >= ?1;",
              bind: { st in sqlite3_bind_double(st, 1, date.timeIntervalSince1970) }) { st in sqlite3_column_double(st, 0) }.first ?? 0
    }

    // MARK: Alerts sent

    /// `projectID` nil means This Mac.
    public func alertWasSent(projectID: UUID?, vulnID: String, level: String) -> Bool {
        !query("SELECT 1 FROM alerts_sent WHERE project_id = ?1 AND vuln_id = ?2 AND level = ?3;", bind: { st in
            bindText(st, 1, projectID?.uuidString ?? "mac")
            bindText(st, 2, vulnID)
            bindText(st, 3, level)
        }) { _ in true }.isEmpty
    }

    public func recordAlertSent(projectID: UUID?, vulnID: String, level: String, at date: Date = Date()) throws {
        try transaction {
            try exec("INSERT OR REPLACE INTO alerts_sent (project_id, vuln_id, level, sent_at) VALUES (?1, ?2, ?3, ?4);") { st in
                bindText(st, 1, projectID?.uuidString ?? "mac")
                bindText(st, 2, vulnID)
                bindText(st, 3, level)
                sqlite3_bind_double(st, 4, date.timeIntervalSince1970)
            }
        }
    }

    // MARK: Watchlist

    public func watchlist() -> [String] {
        query("SELECT term FROM watchlist ORDER BY added_at, term;", bind: { _ in }) { st in readText(st, 0) }
    }

    public func addWatchlistTerm(_ term: String, at date: Date = Date()) throws {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try transaction {
            try exec("INSERT OR IGNORE INTO watchlist (term, added_at) VALUES (?1, ?2);") { st in
                bindText(st, 1, trimmed)
                sqlite3_bind_double(st, 2, date.timeIntervalSince1970)
            }
        }
    }

    public func removeWatchlistTerm(_ term: String) throws {
        try transaction {
            try exec("DELETE FROM watchlist WHERE term = ?1;") { st in bindText(st, 1, term) }
        }
    }

    // MARK: Row readers

    func readInventoryItem(_ st: OpaquePointer) -> InventoryItem? {
        guard let scope = Self.scope(projectID: readText(st, 0) ?? "", checkoutPath: readText(st, 1) ?? ""),
              let source = readText(st, 2), let eco = readText(st, 3), let name = readText(st, 4), let version = readText(st, 5)
        else { return nil }
        return InventoryItem(scope: scope, source: source, ecosystem: Ecosystem(eco), name: name, version: version,
                             direct: sqlite3_column_int(st, 6) != 0, depPath: readText(st, 7))
    }

    func readFinding(_ st: OpaquePointer) -> Finding? {
        guard let scope = Self.scope(projectID: readText(st, 1) ?? "", checkoutPath: readText(st, 2) ?? ""),
              let vulnID = readText(st, 3), let eco = readText(st, 5), let package = readText(st, 6), let installed = readText(st, 7)
        else { return nil }
        var f = Finding(
            scope: scope,
            vulnID: vulnID,
            cveID: readText(st, 4),
            ecosystem: Ecosystem(eco),
            package: package,
            installed: installed,
            source: readText(st, 8) ?? "",
            depPath: readText(st, 9),
            direct: sqlite3_column_int(st, 10) != 0,
            fixed: readText(st, 12),
            fixSource: readText(st, 13).flatMap(FixSource.init(rawValue:)) ?? .none,
            possible: sqlite3_column_int(st, 11) != 0,
            status: readText(st, 14).flatMap(FindingStatus.init(rawValue:)) ?? .open,
            agentSessionID: readText(st, 15).flatMap(UUID.init(uuidString:)),
            ignoreReason: readText(st, 16),
            reviewAt: readOptDate(st, 17),
            mitigation: readText(st, 21),
            firstSeenAt: readOptDate(st, 18) ?? Date(),
            lastSeenAt: readOptDate(st, 19) ?? Date(),
            closedAt: readOptDate(st, 20),
            prURL: readText(st, 22)
        )
        if let id = readText(st, 0) { f.id = id }
        return f
    }
}
