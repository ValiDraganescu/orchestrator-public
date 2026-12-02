import Foundation

/// Everything the analyzers look at for one connection. A capture fills
/// `window` (+ `plans`); a structural check leaves them empty and works
/// from the latest table / index statistics and the catalogs alone. A
/// missing part (catalog unreadable, no profile) only silences the
/// analyzers that need it.
public struct FindingsInput: Sendable {
    public var projectID: UUID
    public var connectionID: UUID
    public var captureID: UUID?
    public var mode: Capture.Mode?
    public var window: CaptureWindow?
    /// The latest statistics (the window's last reading, or a fresh one).
    public var tables: [CaptureReading.TableStat]
    public var indexes: [CaptureReading.IndexStat]
    public var catalog: CatalogSnapshot?
    public var profile: ServerProfile?
    /// Plans by query id, for the hottest shapes.
    public var plans: [Int64: QueryPlan]
    /// `prod primary`, `local`, … (`ServerProfile.seenOnLabel`).
    public var seenOn: String
    public var now: Date

    public init(projectID: UUID, connectionID: UUID, captureID: UUID? = nil, mode: Capture.Mode? = nil, window: CaptureWindow? = nil,
                tables: [CaptureReading.TableStat], indexes: [CaptureReading.IndexStat], catalog: CatalogSnapshot?,
                profile: ServerProfile?, plans: [Int64: QueryPlan] = [:], seenOn: String, now: Date = Date()) {
        self.projectID = projectID
        self.connectionID = connectionID
        self.captureID = captureID
        self.mode = mode
        self.window = window
        self.tables = tables
        self.indexes = indexes
        self.catalog = catalog
        self.profile = profile
        self.plans = plans
        self.seenOn = seenOn
        self.now = now
    }

    func table(_ schema: String, _ name: String) -> CaptureReading.TableStat? {
        tables.first { $0.schema == schema && $0.name == name }
    }

    func indexStat(_ schema: String, _ name: String) -> CaptureReading.IndexStat? {
        indexes.first { $0.schema == schema && $0.name == name }
    }

    /// A finding of this input (ids, dates, seen-on filled in).
    func finding(_ id: String, _ severity: FindingSeverity, _ category: FindingCategory, title: String, summary: String,
                 stats: [DatabaseFinding.Stat], evidence: String, direction: String, checkSQL: String) -> DatabaseFinding {
        DatabaseFinding(id: id, projectID: projectID, connectionID: connectionID, captureID: captureID, severity: severity,
                        category: category, title: title, summary: summary, stats: stats, evidence: evidence, direction: direction,
                        checkSQL: checkSQL, seenOn: [seenOn], firstSeen: now, lastSeen: now)
    }

    /// Query findings from sampling say so in their summary.
    func querySummary(_ text: String) -> String {
        mode == .sampling ? text + " · partial (sampled)" : text
    }

    /// `pg_stat_statements` or `pg_stat_activity samples`.
    var querySource: String { mode == .sampling ? "pg_stat_activity samples" : "pg_stat_statements" }

    /// `mean_exec_time` (PG13+) or `mean_time`.
    var meanColumn: String { (profile?.versionNumber ?? 130_000) >= 130_000 ? "mean_exec_time" : "mean_time" }
}

/// Runs every analyzer. Findings only describe: each says what was seen,
/// where to look, and a read-only SQL to re-check it; none says what to run.
///
/// Severity rules (documented per analyzer, summed up in the feature's
/// CLAUDE.md):
/// - query shapes: by share of database time in the window,
/// - indexes: by size (unused / duplicate) and table rows (missing FK),
/// - bloat: by dead-tuple ratio, stale statistics: by rows changed,
/// - readiness: what the capture couldn't see.
public enum FindingsAnalysis {
    /// Tables smaller than this are left alone by the scan findings
    /// (a sequential scan of them is what the planner should do).
    static let bigTableRows: Int64 = 10_000
    /// Below this, a table is too small for index findings to matter.
    static let smallTableRows: Int64 = 1_000

    public static func run(_ input: FindingsInput) -> [DatabaseFinding] {
        var out: [DatabaseFinding] = []
        if input.window != nil {
            out += QueryAnalyzers.findings(input)
            out += IndexAnalyzers.unused(input)
        }
        out += structural(input)
        out += ReadinessFindings.findings(input)
        // One finding per id (two analyzers never share a prefix; this
        // only guards against a table listed twice).
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
            .sorted { $0.severity != $1.severity ? $0.severity < $1.severity : $0.id < $1.id }
    }

    /// What needs no capture: duplicate and missing-FK indexes, bloat,
    /// stale statistics.
    public static func structural(_ input: FindingsInput) -> [DatabaseFinding] {
        IndexAnalyzers.duplicates(input) + IndexAnalyzers.missingForeignKeyIndexes(input)
            + TableAnalyzers.bloat(input) + TableAnalyzers.staleStatistics(input)
    }

    /// Id prefixes a structural check produces: it may mark only these
    /// gone (a capture marks every prefix).
    public static let structuralPrefixes = ["indexes/duplicate/", "indexes/missing-fk/", "bloat/", "stats/stale/", "readiness/"]
}
