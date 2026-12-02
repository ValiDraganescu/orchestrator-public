import Foundation

/// The SQL of one capture reading and how its answer becomes a
/// `CaptureReading`. A reading is a handful of small reads of statistics
/// views, run read-only on the background session:
///
/// 1. server: `pg_postmaster_start_time()` (+ `pg_stat_statements_info`
///    `dealloc` / `stats_reset` on PG14+),
/// 2. `pg_stat_statements` of this database (statements mode only),
/// 3. `pg_stat_user_tables`,
/// 4. `pg_stat_user_indexes` + sizes.
///
/// Column names differ by version: `total_exec_time` (PG13+) vs
/// `total_time`, `shared_blk_read_time` (PG17+) vs `blk_read_time`,
/// `toplevel` (PG14+).
enum ReadingQueries {
    /// Query texts longer than this are cut (and never explained).
    static let queryTextLimit = 2_000

    /// `AND <column> IN (…)` for the connection's schemas, or the system
    /// schemas left out when it lists none.
    static func schemaFilter(_ column: String, schemas: [String]) -> String {
        if schemas.isEmpty {
            return "\(column) NOT IN ('pg_catalog', 'information_schema') AND \(column) !~ '^pg_'"
        }
        return "\(column) IN (\(schemas.map(FindingText.literal).joined(separator: ", ")))"
    }

    static func serverSQL(_ profile: ServerProfile, mode: Capture.Mode) -> String {
        if mode == .statements, profile.versionNumber >= 140_000 {
            return """
                SELECT extract(epoch FROM pg_postmaster_start_time())::float8, i.dealloc, extract(epoch FROM i.stats_reset)::float8
                  FROM pg_stat_statements_info i
                """
        }
        return "SELECT extract(epoch FROM pg_postmaster_start_time())::float8, NULL::bigint, NULL::float8"
    }

    static func statementsSQL(_ profile: ServerProfile) -> String {
        let v = profile.versionNumber
        let total = v >= 130_000 ? "total_exec_time" : "total_time"
        let readTime = v >= 170_000 ? "shared_blk_read_time" : "blk_read_time"
        let toplevel = v >= 140_000 ? " AND toplevel" : ""
        return """
            SELECT queryid, userid, dbid, left(query, \(queryTextLimit)), calls, \(total), rows, shared_blks_hit, shared_blks_read, \(readTime)
              FROM pg_stat_statements
             WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database()) AND queryid IS NOT NULL\(toplevel)
            """
    }

    static func tablesSQL(schemas: [String]) -> String {
        """
        SELECT schemaname, relname, seq_scan, seq_tup_read, idx_scan, n_live_tup, n_dead_tup, n_mod_since_analyze,
               extract(epoch FROM last_autovacuum)::float8, extract(epoch FROM last_autoanalyze)::float8,
               extract(epoch FROM last_analyze)::float8
          FROM pg_stat_user_tables
         WHERE \(schemaFilter("schemaname", schemas: schemas))
        """
    }

    static func indexesSQL(schemas: [String]) -> String {
        """
        SELECT schemaname, relname, indexrelname, idx_scan, pg_relation_size(indexrelid)::bigint
          FROM pg_stat_user_indexes
         WHERE \(schemaFilter("schemaname", schemas: schemas))
        """
    }

    /// The whole reading as one script: server, [statements,] tables, indexes.
    static func readingSQL(_ profile: ServerProfile, mode: Capture.Mode, schemas: [String]) -> String {
        var parts = [serverSQL(profile, mode: mode)]
        if mode == .statements { parts.append(statementsSQL(profile)) }
        parts.append(tablesSQL(schemas: schemas))
        parts.append(indexesSQL(schemas: schemas))
        return parts.joined(separator: ";\n") + ";"
    }

    /// A reading from `readingSQL`'s results. Sampling mode passes its
    /// accumulated statements in `sampled`.
    static func parseReading(_ run: QueryRun, mode: Capture.Mode, takenAt: Date,
                             sampled: [CaptureReading.StatementStat] = []) throws -> CaptureReading {
        let expected = mode == .statements ? 4 : 3
        guard run.statements.count == expected else {
            throw DatabaseClientError("A capture reading came back with \(run.statements.count) results, expected \(expected).")
        }
        let server = ResultRows(run.statements[0])
        var i = 1
        var statements = sampled
        if mode == .statements {
            statements = parseStatements(run.statements[1])
            i = 2
        }
        return CaptureReading(
            takenAt: takenAt,
            serverStartedAt: server.date(0, 0),
            statementsResetAt: server.date(0, 2),
            deallocations: server.int64(0, 1),
            statements: statements,
            tables: parseTables(run.statements[i]),
            indexes: parseIndexes(run.statements[i + 1]))
    }

    static func parseStatements(_ result: StatementResult) -> [CaptureReading.StatementStat] {
        let r = ResultRows(result)
        return (0..<r.count).compactMap { row in
            guard let queryID = r.int64(row, 0) else { return nil }
            return CaptureReading.StatementStat(
                queryID: queryID,
                userID: UInt32(clamping: r.int64(row, 1) ?? 0),
                databaseID: UInt32(clamping: r.int64(row, 2) ?? 0),
                query: r.string(row, 3) ?? "",
                calls: r.int64(row, 4) ?? 0,
                totalExecTimeMs: r.double(row, 5) ?? 0,
                rows: r.int64(row, 6) ?? 0,
                sharedBlocksHit: r.int64(row, 7) ?? 0,
                sharedBlocksRead: r.int64(row, 8) ?? 0,
                blockReadTimeMs: r.double(row, 9))
        }
    }

    static func parseTables(_ result: StatementResult) -> [CaptureReading.TableStat] {
        let r = ResultRows(result)
        return (0..<r.count).compactMap { row in
            guard let schema = r.string(row, 0), let name = r.string(row, 1) else { return nil }
            return CaptureReading.TableStat(
                schema: schema, name: name,
                seqScan: r.int64(row, 2) ?? 0,
                seqTupRead: r.int64(row, 3) ?? 0,
                idxScan: r.int64(row, 4),
                liveTuples: r.int64(row, 5) ?? 0,
                deadTuples: r.int64(row, 6) ?? 0,
                modsSinceAnalyze: r.int64(row, 7) ?? 0,
                lastAutovacuum: r.date(row, 8),
                lastAutoanalyze: r.date(row, 9),
                lastAnalyze: r.date(row, 10))
        }
    }

    static func parseIndexes(_ result: StatementResult) -> [CaptureReading.IndexStat] {
        let r = ResultRows(result)
        return (0..<r.count).compactMap { row in
            guard let schema = r.string(row, 0), let table = r.string(row, 1), let name = r.string(row, 2) else { return nil }
            return CaptureReading.IndexStat(schema: schema, table: table, name: name, idxScan: r.int64(row, 3) ?? 0,
                                            sizeBytes: r.int64(row, 4) ?? 0)
        }
    }

    /// Keeps each query text once per capture: a statement whose text an
    /// earlier reading of the capture already stored gets `""`, so 24
    /// readings of 5,000 shapes don't store the texts 24 times.
    /// `CaptureDeltas` reads texts back from the first reading that has one.
    static func compactTexts(_ reading: inout CaptureReading, alreadyStored: inout Set<StatementKey>) {
        for i in reading.statements.indices {
            let key = StatementKey(reading.statements[i])
            if alreadyStored.contains(key) {
                reading.statements[i].query = ""
            } else if !reading.statements[i].query.isEmpty {
                alreadyStored.insert(key)
            }
        }
    }
}

/// One query shape in pg_stat_statements: (queryid, user, database).
struct StatementKey: Hashable, Sendable {
    var queryID: Int64
    var userID: UInt32
    var databaseID: UInt32

    init(_ s: CaptureReading.StatementStat) {
        queryID = s.queryID
        userID = s.userID
        databaseID = s.databaseID
    }
}
