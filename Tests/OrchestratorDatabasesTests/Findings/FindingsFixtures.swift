import Foundation
@testable import OrchestratorDatabases

/// Builders for synthetic readings, catalogs and profiles.
enum Fixture {
    static let projectID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
    static let connectionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func stmt(_ id: Int64, _ query: String = "", calls: Int64, ms: Double, rows: Int64 = 0, hit: Int64 = 0,
                     read: Int64 = 0) -> CaptureReading.StatementStat {
        CaptureReading.StatementStat(queryID: id, userID: 10, databaseID: 5, query: query, calls: calls, totalExecTimeMs: ms,
                                     rows: rows, sharedBlocksHit: hit, sharedBlocksRead: read)
    }

    static func table(_ name: String, schema: String = "public", seq: Int64 = 0, live: Int64 = 100_000, dead: Int64 = 0,
                      mods: Int64 = 0, autovacuum: Date? = nil, analyze: Date? = nil) -> CaptureReading.TableStat {
        CaptureReading.TableStat(schema: schema, name: name, seqScan: seq, seqTupRead: 0, idxScan: 0, liveTuples: live, deadTuples: dead,
                                 modsSinceAnalyze: mods, lastAutovacuum: autovacuum, lastAutoanalyze: nil, lastAnalyze: analyze)
    }

    static func index(_ name: String, table: String, schema: String = "public", scans: Int64, size: Int64 = 20 * 1_048_576) -> CaptureReading.IndexStat {
        CaptureReading.IndexStat(schema: schema, table: table, name: name, idxScan: scans, sizeBytes: size)
    }

    static func reading(at hours: Double, started: Date? = t0, reset: Date? = nil, dealloc: Int64? = nil,
                        statements: [CaptureReading.StatementStat] = [], tables: [CaptureReading.TableStat] = [],
                        indexes: [CaptureReading.IndexStat] = []) -> CaptureReading {
        CaptureReading(takenAt: t0.addingTimeInterval(hours * 3_600), serverStartedAt: started, statementsResetAt: reset,
                       deallocations: dealloc, statements: statements, tables: tables, indexes: indexes)
    }

    static func profile(version: Int = 170_002, replica: Bool = false, statements: Bool = true, max: Int? = 5_000, used: Int? = 100,
                        hidden: Int? = 0, io: Bool = true, superuser: Bool = false, readAll: Bool = true) -> ServerProfile {
        ServerProfile(versionNumber: version, isReplica: replica, statementsExtensionVersion: statements ? "1.11" : nil,
                      statementsLibraryLoaded: statements, statementsReadable: statements, statementsMax: statements ? max : nil,
                      statementsUsed: statements ? used : nil, insufficientPrivilegeCount: statements ? hidden : nil, trackIOTiming: io,
                      isSuperuser: superuser, readsAllStats: readAll, serverStartedAt: t0.addingTimeInterval(-86_400 * 30),
                      statsResetAt: t0.addingTimeInterval(-86_400 * 30), user: "app", database: "billing", computesQueryID: true)
    }

    static func input(window: CaptureWindow? = nil, tables: [CaptureReading.TableStat], indexes: [CaptureReading.IndexStat] = [],
                      catalog: CatalogSnapshot?, profile: ServerProfile? = Fixture.profile(), plans: [Int64: QueryPlan] = [:],
                      mode: Capture.Mode? = .statements, now: Date? = nil) -> FindingsInput {
        FindingsInput(projectID: projectID, connectionID: connectionID, captureID: window == nil ? nil : UUID(), mode: mode, window: window,
                      tables: tables, indexes: indexes, catalog: catalog, profile: profile, plans: plans, seenOn: "prod primary",
                      now: now ?? t0.addingTimeInterval(86_400))
    }

    static func window(_ readings: [CaptureReading], hours: Double = 24) -> CaptureWindow {
        CaptureDeltas.window(readings, start: t0, end: t0.addingTimeInterval(hours * 3_600))!
    }

    static func finding(_ id: String, connection: UUID = connectionID, captureID: UUID? = nil, status: DatabaseFinding.Status = .open,
                        seenOn: [String] = ["prod primary"], isNew: Bool = false, firstSeen: Date = t0) -> DatabaseFinding {
        DatabaseFinding(id: id, projectID: projectID, connectionID: connection, captureID: captureID, severity: .low, category: .indexes,
                        title: id, summary: "", stats: [], evidence: "", direction: "", checkSQL: "", seenOn: seenOn, status: status,
                        firstSeen: firstSeen, lastSeen: firstSeen, isNew: isNew)
    }

    /// `public.invoices` (paid_at, customer_id, …), `public.customers`
    /// (email, name), `public.payments` → invoices.
    static var catalog: CatalogSnapshot {
        CatalogSnapshot(
            tables: [
                .init(schema: "public", name: "invoices", sizeBytes: Int64(300 * 1_048_576), columns: ["id", "customer_id", "paid_at", "due_at", "metadata"]),
                .init(schema: "public", name: "customers", sizeBytes: Int64(20 * 1_048_576), columns: ["id", "email", "name"]),
                .init(schema: "public", name: "payments", sizeBytes: Int64(50 * 1_048_576), columns: ["id", "invoice_id", "amount"]),
            ],
            indexes: [
                .init(schema: "public", table: "invoices", name: "invoices_pkey", columns: ["id"], isUnique: true, isPrimary: true,
                      backsConstraint: true, definition: "CREATE UNIQUE INDEX invoices_pkey ON public.invoices USING btree (id)"),
                .init(schema: "public", table: "invoices", name: "invoices_customer_idx", columns: ["customer_id"],
                      definition: "CREATE INDEX invoices_customer_idx ON public.invoices USING btree (customer_id)", sizeBytes: Int64(7 * 1_048_576)),
                .init(schema: "public", table: "invoices", name: "invoices_customer_due_idx", columns: ["customer_id", "due_at"],
                      definition: "CREATE INDEX invoices_customer_due_idx ON public.invoices USING btree (customer_id, due_at)"),
                .init(schema: "public", table: "invoices", name: "invoices_meta_gin", columns: ["metadata"], method: "gin",
                      definition: "CREATE INDEX invoices_meta_gin ON public.invoices USING gin (metadata)", sizeBytes: Int64(61 * 1_048_576)),
                .init(schema: "public", table: "customers", name: "customers_pkey", columns: ["id"], isUnique: true, isPrimary: true,
                      backsConstraint: true, definition: "CREATE UNIQUE INDEX customers_pkey ON public.customers USING btree (id)"),
                .init(schema: "public", table: "customers", name: "customers_email_idx", columns: ["email"],
                      definition: "CREATE INDEX customers_email_idx ON public.customers USING btree (email)"),
            ],
            foreignKeys: [
                .init(schema: "public", table: "payments", name: "payments_invoice_id_fkey", columns: ["invoice_id"], referencedTable: "invoices"),
                .init(schema: "public", table: "invoices", name: "invoices_customer_id_fkey", columns: ["customer_id"], referencedTable: "customers"),
            ],
            oldestTransactionAge: 31 * 3_600)
    }

    static func seqScanPlan(table: String, alias: String, filter: String, columns: [String], generic: Bool = true) -> QueryPlan {
        QueryPlan(generic: generic, seqScans: [.init(schema: "public", table: table, alias: alias, filter: filter, filterColumns: columns,
                                                     estimatedRows: 1_000)])
    }
}
