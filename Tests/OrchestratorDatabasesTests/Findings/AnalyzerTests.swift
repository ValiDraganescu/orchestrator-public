import XCTest
@testable import OrchestratorDatabases

final class AnalyzerTests: XCTestCase {
    typealias F = Fixture

    private let seqScanQuery = "SELECT i.id, i.total FROM invoices i WHERE i.paid_at >= $1"

    /// A 24 h window: shape 1 (the seq scan) 30%, shape 2 60%, shape 3 10%.
    private func queryWindow(seqScanID: Int64 = 1, extra: [CaptureReading.StatementStat] = [], extraEnd: [CaptureReading.StatementStat] = []) -> CaptureWindow {
        F.window([
            F.reading(at: 0, statements: [F.stmt(seqScanID, seqScanQuery, calls: 0, ms: 0),
                                          F.stmt(2, "SELECT * FROM report_rollup($1)", calls: 0, ms: 0),
                                          F.stmt(3, "SELECT 1", calls: 0, ms: 0)] + extra),
            F.reading(at: 24, statements: [F.stmt(seqScanID, calls: 3_410, ms: 300_000, rows: 3_410),
                                           F.stmt(2, calls: 100, ms: 600_000, rows: 100, hit: 50, read: 50),
                                           F.stmt(3, calls: 1_000_000, ms: 100_000, rows: 1_000_000)] + extraEnd),
        ])
    }

    private let bigTables = [F.table("invoices", live: 318_000), F.table("customers", live: 50_000), F.table("payments", live: 290_000)]

    func testSeqScanOnABigTableIsAFindingThatDescribesWithoutFixing() throws {
        let w = queryWindow()
        let plan = F.seqScanPlan(table: "invoices", alias: "i", filter: "(i.paid_at >= $1)", columns: ["paid_at"])
        let out = FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: F.catalog, plans: [1: plan]))
        let f = try XCTUnwrap(out.first { $0.id == "queries/seq-scan/public.invoices/paid_at" })
        XCTAssertEqual(f.severity, .high)
        XCTAssertEqual(f.category, .queries)
        XCTAssertEqual(f.summary, "pg_stat_statements · 3,410 calls/day · 88 ms mean")
        XCTAssertEqual(f.stats.map(\.value), ["3,410", "88 ms", "30%", "318k"])
        XCTAssertTrue(f.evidence.contains("No index on public.invoices has paid_at as its leading column."), f.evidence)
        XCTAssertFalse((f.direction + f.evidence).uppercased().contains("CREATE INDEX"))
        XCTAssertTrue(f.checkSQL.contains("WHERE queryid = 1;"))
        XCTAssertTrue(f.checkSQL.contains("EXPLAIN (GENERIC_PLAN)\n\(seqScanQuery);"))
        XCTAssertEqual(f.seenOn, ["prod primary"])
        // Covered by the seq-scan finding: no separate hot finding for it.
        XCTAssertNil(out.first { $0.id == "queries/hot/1" })
    }

    func testSeqScanFingerprintIsStableAcrossQueryIDs() {
        let plan = F.seqScanPlan(table: "invoices", alias: "i", filter: "(i.paid_at >= $1)", columns: ["paid_at"])
        let a = FindingsAnalysis.run(F.input(window: queryWindow(seqScanID: 1), tables: bigTables, catalog: F.catalog, plans: [1: plan]))
        let b = FindingsAnalysis.run(F.input(window: queryWindow(seqScanID: 99), tables: bigTables, catalog: F.catalog, plans: [99: plan]))
        XCTAssertEqual(a.map(\.id).filter { $0.hasPrefix("queries/seq-scan") }, b.map(\.id).filter { $0.hasPrefix("queries/seq-scan") })
        XCTAssertFalse(a.filter { $0.id.hasPrefix("queries/seq-scan") }.isEmpty)
    }

    func testSmallTableSeqScanIsNotAFinding() {
        let plan = F.seqScanPlan(table: "invoices", alias: "i", filter: "(i.paid_at >= $1)", columns: ["paid_at"])
        let out = FindingsAnalysis.run(F.input(window: queryWindow(), tables: [F.table("invoices", live: 900)], catalog: F.catalog, plans: [1: plan]))
        XCTAssertTrue(out.filter { $0.id.hasPrefix("queries/seq-scan") }.isEmpty)
    }

    func testHotShapeWithoutASeqScan() throws {
        let out = FindingsAnalysis.run(F.input(window: queryWindow(), tables: bigTables, catalog: F.catalog))
        let hot = try XCTUnwrap(out.first { $0.id == "queries/hot/2" })
        XCTAssertEqual(hot.severity, .medium)
        XCTAssertEqual(hot.title, "One query shape takes 60% of database time")
        XCTAssertTrue(hot.evidence.contains("50% of the blocks it touched came from disk"), hot.evidence)
        XCTAssertNil(out.first { $0.id == "queries/hot/3" })
    }

    func testFunctionWrappedColumnWithoutExpressionIndex() throws {
        let q = "SELECT id, name FROM customers WHERE lower(email) = $1"
        let w = queryWindow(extra: [F.stmt(7, q, calls: 0, ms: 0)], extraEnd: [F.stmt(7, calls: 22_000, ms: 902_000)])
        let out = FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: F.catalog))
        let f = try XCTUnwrap(out.first { $0.id == "queries/function-wrapped/public.customers/lower(email)" })
        XCTAssertEqual(f.severity, .medium)
        XCTAssertTrue(f.evidence.contains("is a plain btree (customers_email_idx)"), f.evidence)
        XCTAssertTrue(f.direction.contains("An expression index on lower(email)"), f.direction)

        var withIndex = F.catalog
        withIndex.indexes.append(.init(schema: "public", table: "customers", name: "customers_lower_email", columns: [nil],
                                       definition: "CREATE INDEX customers_lower_email ON public.customers USING btree (lower((email)::text))"))
        let none = FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: withIndex))
        XCTAssertNil(none.first { $0.id.hasPrefix("queries/function-wrapped") })
    }

    func testFunctionWrappedResolvesAliases() {
        let q = "SELECT c.id FROM invoices i JOIN customers AS c ON c.id = i.customer_id WHERE upper(c.name) = $1"
        let w = queryWindow(extra: [F.stmt(8, q, calls: 0, ms: 0)], extraEnd: [F.stmt(8, calls: 5_000, ms: 10_000)])
        let out = FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: F.catalog))
        let f = out.first { $0.id == "queries/function-wrapped/public.customers/upper(name)" }
        XCTAssertNotNil(f)
        XCTAssertTrue(f?.evidence.contains("No index on public.customers covers name") ?? false)
    }

    func testLeadingWildcard() throws {
        let built = "SELECT * FROM customers c WHERE c.name ILIKE $1 || $2 || $3"
        let w = queryWindow(extra: [F.stmt(9, built, calls: 0, ms: 0)], extraEnd: [F.stmt(9, calls: 400, ms: 80_000)])
        let out = FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: F.catalog))
        let f = try XCTUnwrap(out.first { $0.id == "queries/leading-wildcard/public.customers/name" })
        XCTAssertEqual(f.severity, .medium)
        XCTAssertTrue(f.evidence.contains("built by concatenation"))

        // Raw text from sampling, literal pattern; a trigram index silences it.
        let literal = "SELECT * FROM customers WHERE name LIKE '%smith%'"
        let sampled = queryWindow(extra: [F.stmt(10, literal, calls: 0, ms: 0)], extraEnd: [F.stmt(10, calls: 400, ms: 1_000)])
        let partial = FindingsAnalysis.run(F.input(window: sampled, tables: bigTables, catalog: F.catalog, mode: .sampling))
        let p = try XCTUnwrap(partial.first { $0.id == "queries/leading-wildcard/public.customers/name" })
        XCTAssertTrue(p.summary.hasSuffix("· partial (sampled)"))
        XCTAssertTrue(p.evidence.contains("starts with %"))
        XCTAssertFalse(p.checkSQL.contains("pg_stat_statements"))
        var trgm = F.catalog
        trgm.indexes.append(.init(schema: "public", table: "customers", name: "customers_name_trgm", columns: ["name"], method: "gin",
                                  definition: "CREATE INDEX customers_name_trgm ON public.customers USING gin (name gin_trgm_ops)"))
        XCTAssertNil(FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: trgm)).first { $0.id.hasPrefix("queries/leading-wildcard") })
    }

    // MARK: - Indexes

    private func indexWindow(hours: Double = 24) -> CaptureWindow {
        F.window([
            F.reading(at: 0, tables: bigTables, indexes: [F.index("invoices_meta_gin", table: "invoices", scans: 0, size: 61 * 1_048_576),
                                                         F.index("invoices_customer_idx", table: "invoices", scans: 10),
                                                         F.index("invoices_pkey", table: "invoices", scans: 0)]),
            F.reading(at: hours, tables: bigTables, indexes: [F.index("invoices_meta_gin", table: "invoices", scans: 0, size: 61 * 1_048_576),
                                                             F.index("invoices_customer_idx", table: "invoices", scans: 122),
                                                             F.index("invoices_pkey", table: "invoices", scans: 0)]),
        ], hours: hours)
    }

    func testUnusedIndexOnlyOnAPrimaryOverALongEnoughWindow() throws {
        let w = indexWindow()
        let out = FindingsAnalysis.run(F.input(window: w, tables: bigTables, indexes: w.latest.indexes, catalog: F.catalog))
        let unused = out.filter { $0.id.hasPrefix("indexes/unused/") }
        XCTAssertEqual(unused.map(\.id), ["indexes/unused/public.invoices_meta_gin"])
        let f = try XCTUnwrap(unused.first)
        XCTAssertEqual(f.severity, .medium)
        XCTAssertEqual(f.summary, "public.invoices · 0 scans in 24 h · 61 MB")

        let replica = FindingsAnalysis.run(F.input(window: w, tables: bigTables, indexes: w.latest.indexes, catalog: F.catalog,
                                                   profile: F.profile(replica: true)))
        XCTAssertTrue(replica.filter { $0.id.hasPrefix("indexes/unused/") }.isEmpty)
        XCTAssertNotNil(replica.first { $0.id == "readiness/replica" })

        let short = indexWindow(hours: 2)
        XCTAssertTrue(FindingsAnalysis.run(F.input(window: short, tables: bigTables, catalog: F.catalog))
            .filter { $0.id.hasPrefix("indexes/unused/") }.isEmpty)
        XCTAssertTrue(FindingsAnalysis.run(F.input(window: w, tables: bigTables, catalog: F.catalog, profile: nil))
            .filter { $0.id.hasPrefix("indexes/unused/") }.isEmpty)
    }

    func testDuplicateAndPrefixIndexes() throws {
        var catalog = F.catalog
        catalog.indexes.append(.init(schema: "public", table: "customers", name: "customers_email_idx2", columns: ["email"],
                                     definition: "CREATE INDEX customers_email_idx2 ON public.customers USING btree (email)"))
        let out = FindingsAnalysis.structural(F.input(tables: bigTables, catalog: catalog))
        let prefix = try XCTUnwrap(out.first { $0.id == "indexes/duplicate/public.invoices_customer_idx" })
        XCTAssertEqual(prefix.severity, .low)
        XCTAssertEqual(prefix.summary, "a prefix of invoices_customer_due_idx")
        let exact = try XCTUnwrap(out.first { $0.id == "indexes/duplicate/public.customers_email_idx2" })
        XCTAssertEqual(exact.severity, .medium)
        XCTAssertNil(out.first { $0.id == "indexes/duplicate/public.customers_email_idx" })
        XCTAssertNil(out.first { $0.id.contains("pkey") })
    }

    func testForeignKeyWithoutAnIndex() throws {
        let out = FindingsAnalysis.structural(F.input(tables: bigTables, catalog: F.catalog))
        let fks = out.filter { $0.id.hasPrefix("indexes/missing-fk/") }
        XCTAssertEqual(fks.map(\.id), ["indexes/missing-fk/public.payments(invoice_id)"])
        let f = try XCTUnwrap(fks.first)
        XCTAssertEqual(f.severity, .low)
        let small = FindingsAnalysis.structural(F.input(tables: [F.table("payments", live: 50)], catalog: F.catalog))
        XCTAssertTrue(small.filter { $0.id.hasPrefix("indexes/missing-fk/") }.isEmpty)
    }

    // MARK: - Tables

    func testBloatAndStaleStatistics() throws {
        let now = F.t0
        let tables = [
            F.table("invoice_items", live: 1_200_000, dead: 740_000, autovacuum: now.addingTimeInterval(-9 * 86_400)),
            F.table("invoices", live: 100_000, mods: 31_000, analyze: now.addingTimeInterval(-9 * 86_400)),
            F.table("tiny", live: 10, dead: 50),
        ]
        var catalog = F.catalog
        catalog.tables.append(.init(schema: "public", name: "invoice_items", sizeBytes: Int64(400 * 1_048_576), columns: ["id"]))
        let out = FindingsAnalysis.structural(F.input(tables: tables, catalog: catalog, now: now))
        let bloat = try XCTUnwrap(out.first { $0.id == "bloat/public.invoice_items" })
        XCTAssertEqual(bloat.severity, .medium)
        XCTAssertEqual(bloat.title, "invoice_items is 38% dead rows")
        XCTAssertEqual(bloat.summary, "autovacuum last ran 9 days ago")
        XCTAssertEqual(bloat.stats.map(\.value), ["740k", "1.2M", "9 days", "≈ 153 MB"])
        XCTAssertTrue(bloat.evidence.contains("A transaction has been open for 31 hours"), bloat.evidence)
        XCTAssertNil(out.first { $0.id == "bloat/public.tiny" })

        let stale = try XCTUnwrap(out.first { $0.id == "stats/stale/public.invoices" })
        XCTAssertEqual(stale.severity, .info)
        XCTAssertEqual(stale.summary, "31% of rows changed since the last ANALYZE")
    }

    func testReadinessFindings() {
        let ids = { (p: ServerProfile) in Set(ReadinessFindings.findings(F.input(tables: [], catalog: nil, profile: p)).map(\.id)) }
        XCTAssertEqual(ids(F.profile()), [])
        XCTAssertEqual(ids(F.profile(statements: false, io: false)), ["readiness/pg-stat-statements-off", "readiness/track-io-timing-off"])
        XCTAssertEqual(ids(F.profile(used: 4_700, hidden: 12, readAll: false)), ["readiness/insufficient-privilege", "readiness/statements-near-max"])
        XCTAssertEqual(ids(F.profile(replica: true)), ["readiness/replica"])
    }

    // MARK: - Plans

    func testPlanReaderFindsSeqScansAndTheirFilterColumns() throws {
        let json = """
        [{"Plan": {"Node Type": "Hash Join", "Plans": [
          {"Node Type": "Seq Scan", "Relation Name": "invoices", "Schema": "public", "Alias": "i", "Plan Rows": 1190,
           "Filter": "((i.paid_at >= (now() - '30 days'::interval)) AND (i.status = 'x.y'::text))"},
          {"Node Type": "Index Scan", "Relation Name": "customers", "Schema": "public", "Alias": "c"}]}}]
        """
        let plan = try XCTUnwrap(PlanReader.parse(json: json, generic: true))
        XCTAssertEqual(plan.seqScans.count, 1)
        XCTAssertEqual(plan.seqScans[0].filterColumns, ["paid_at", "status"])
        XCTAssertEqual(plan.seqScans[0].estimatedRows, 1190)

        let p16 = F.profile(version: 160_004)
        let p15 = F.profile(version: 150_008)
        XCTAssertEqual(PlanReader.explainSQL(for: "SELECT * FROM t WHERE a = $1", profile: p16)?.generic, true)
        XCTAssertTrue(PlanReader.explainSQL(for: "SELECT * FROM t WHERE a = $1", profile: p16)?.sql.contains("EXPLAIN (GENERIC_PLAN, VERBOSE, FORMAT JSON)") ?? false)
        XCTAssertNil(PlanReader.explainSQL(for: "SELECT * FROM t WHERE a = $1", profile: p15))
        XCTAssertEqual(PlanReader.explainSQL(for: "SELECT * FROM t", profile: p15)?.generic, false)
        XCTAssertNil(PlanReader.explainSQL(for: "<insufficient privilege>", profile: p16))
        XCTAssertNil(PlanReader.explainSQL(for: "VACUUM t", profile: p16))
        XCTAssertNil(PlanReader.explainSQL(for: "SELECT 1; SELECT 2", profile: p16))
        XCTAssertEqual(PlanReader.explainable("SELECT * FROM t WHERE at >= now() - interval $1 AND d = DATE $2"),
                       "SELECT * FROM t WHERE at >= now() - $1::interval AND d = $2::DATE")
    }

    func testReadingSQLFollowsTheServerVersion() {
        XCTAssertTrue(ReadingQueries.statementsSQL(F.profile(version: 170_002)).contains("shared_blk_read_time"))
        XCTAssertTrue(ReadingQueries.statementsSQL(F.profile(version: 160_000)).contains("blk_read_time"))
        XCTAssertTrue(ReadingQueries.statementsSQL(F.profile(version: 130_000)).contains("total_exec_time"))
        XCTAssertFalse(ReadingQueries.statementsSQL(F.profile(version: 130_000)).contains("toplevel"))
        XCTAssertTrue(ReadingQueries.statementsSQL(F.profile(version: 120_000)).contains("total_time"))
        XCTAssertTrue(ReadingQueries.serverSQL(F.profile(version: 140_000), mode: .statements).contains("pg_stat_statements_info"))
        XCTAssertFalse(ReadingQueries.serverSQL(F.profile(version: 130_000), mode: .statements).contains("pg_stat_statements_info"))
        XCTAssertFalse(ReadingQueries.readingSQL(F.profile(), mode: .sampling, schemas: []).contains("FROM pg_stat_statements\n"))
        XCTAssertTrue(ReadingQueries.tablesSQL(schemas: ["billing", "o'x"]).contains("schemaname IN ('billing', 'o''x')"))
    }

    func testParsesAReadingAndAProfile() throws {
        let run = QueryRun(statements: [
            StatementResult(rows: [["1800000000.5", "3", "1799990000"]]),
            StatementResult(rows: [["-4127730017716553231", "10", "5", "SELECT 1", "7", "12.5", "7", "100", "2", nil]]),
            StatementResult(rows: [["public", "t", "4", "400", nil, "100", "3", "9", "1799000000", nil, nil]]),
            StatementResult(rows: [["public", "t", "t_pkey", "11", "8192"]]),
        ], duration: 0, startedAt: F.t0)
        let r = try ReadingQueries.parseReading(run, mode: .statements, takenAt: F.t0)
        XCTAssertEqual(r.serverStartedAt, Date(timeIntervalSince1970: 1_800_000_000.5))
        XCTAssertEqual(r.deallocations, 3)
        XCTAssertEqual(r.statements.first?.queryID, -4127730017716553231)
        XCTAssertEqual(r.statements.first?.totalExecTimeMs, 12.5)
        XCTAssertNil(r.statements.first?.blockReadTimeMs)
        XCTAssertNil(r.tables.first?.idxScan)
        XCTAssertEqual(r.tables.first?.lastAutovacuum, Date(timeIntervalSince1970: 1_799_000_000))
        XCTAssertEqual(r.indexes.first?.sizeBytes, 8192)

        let profile = try ServerProfile.parse(
            StatementResult(rows: [["170002", "f", "1.11", "5000", "on", "f", "t", "1799000000", nil, "app", "billing", "auto"]]),
            statementsCount: StatementResult(rows: [["412", "3"]]))
        XCTAssertEqual(profile.majorVersion, 17)
        XCTAssertEqual(profile.captureMode, .statements)
        XCTAssertEqual(profile.statementsUsed, 412)
        XCTAssertEqual(profile.statementsMax, 5_000)
        XCTAssertTrue(profile.readsAllQueryText)
        let off = try ServerProfile.parse(
            StatementResult(rows: [["150002", "t", nil, nil, "off", "f", "f", "1799000000", nil, "app", "billing", nil]]),
            statementsCount: nil)
        XCTAssertEqual(off.captureMode, .sampling)
        XCTAssertTrue(off.isReplica)
        XCTAssertFalse(off.statementsLibraryLoaded)
    }

    func testReadinessChecksAskPolitelyForExactSettings() {
        let conn = DatabaseConnection(projectID: F.projectID, name: "billing", environment: .prod, database: "billing", user: "app")
        let checks = Readiness.checks(F.profile(version: 150_000, statements: false, io: false, readAll: false), connection: conn, now: F.t0)
        let byID = Dictionary(checks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID["pg_stat_statements"]?.level, .warning)
        XCTAssertTrue(byID["pg_stat_statements"]?.request?.contains("shared_preload_libraries = 'pg_stat_statements'") ?? false)
        XCTAssertTrue(byID["query_text"]?.request?.contains("GRANT pg_read_all_stats TO app;") ?? false)
        XCTAssertTrue(byID["track_io_timing"]?.request?.contains("ALTER SYSTEM SET track_io_timing = on; SELECT pg_reload_conf();") ?? false)
        XCTAssertEqual(byID["generic_plans"]?.level, .warning)
        XCTAssertEqual(byID["primary"]?.level, .ok)
        XCTAssertFalse(checks.contains { $0.level == .blocking })
        XCTAssertEqual(ServerProfile.seenOnLabel(conn, isReplica: false), "prod primary")
        XCTAssertEqual(ServerProfile.seenOnLabel(conn, isReplica: true), "prod replica")
        var local = conn
        local.environment = .local
        XCTAssertEqual(ServerProfile.seenOnLabel(local, isReplica: false), "local")
    }
}
