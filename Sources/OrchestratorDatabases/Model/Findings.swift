import Foundation

public enum FindingSeverity: String, Codable, CaseIterable, Sendable, Comparable {
    case high
    case medium
    case low
    case info

    public var title: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        case .info: return "Info"
        }
    }

    private var rank: Int {
        switch self {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        case .info: return 3
        }
    }

    public static func < (a: FindingSeverity, b: FindingSeverity) -> Bool { a.rank < b.rank }
}

public enum FindingCategory: String, Codable, CaseIterable, Sendable {
    case queries
    case indexes
    case bloat
    case schema
    case stats
    /// Something the capture itself needs (pg_stat_statements off, a role
    /// that can't read query text, a replica instead of the primary).
    case readiness
}

/// One problem found in a database. Findings only describe: what was
/// seen, where to look, and the SQL that re-checks it. Fixing is someone
/// else's job, so every finding copies cleanly (`FindingFormatter`).
public struct DatabaseFinding: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case open
        /// Set aside by the operator, with a reason.
        case setAside
        /// A later scan no longer saw it.
        case gone
    }

    public struct Stat: Codable, Hashable, Sendable {
        public var label: String
        public var value: String
        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    /// Stable fingerprint: `indexes/unused/billing.invoices_meta_gin`.
    /// The same problem keeps its id across scans, so a pasted finding can
    /// be recognised again.
    public var id: String
    public var projectID: UUID
    public var connectionID: UUID
    /// The capture whose readings produced it; nil = a structural check.
    public var captureID: UUID?
    public var severity: FindingSeverity
    public var category: FindingCategory
    public var title: String
    /// One line under the title (`pg_stat_statements · 3,410 calls/day`).
    public var summary: String
    public var stats: [Stat]
    /// What we saw: the evidence, in sentences.
    public var evidence: String
    /// Where to look: a direction, never a fix.
    public var direction: String
    /// SQL that re-checks the finding (read-only).
    public var checkSQL: String
    /// Which servers it was seen on (`prod primary`, `local`).
    public var seenOn: [String]
    public var status: Status
    public var asideReason: String?
    public var firstSeen: Date
    public var lastSeen: Date
    /// True when the previous capture of the same connection didn't have it.
    public var isNew: Bool

    public init(id: String, projectID: UUID, connectionID: UUID, captureID: UUID?, severity: FindingSeverity, category: FindingCategory,
                title: String, summary: String, stats: [Stat], evidence: String, direction: String, checkSQL: String,
                seenOn: [String], status: Status = .open, asideReason: String? = nil, firstSeen: Date = Date(),
                lastSeen: Date = Date(), isNew: Bool = false) {
        self.id = id
        self.projectID = projectID
        self.connectionID = connectionID
        self.captureID = captureID
        self.severity = severity
        self.category = category
        self.title = title
        self.summary = summary
        self.stats = stats
        self.evidence = evidence
        self.direction = direction
        self.checkSQL = checkSQL
        self.seenOn = seenOn
        self.status = status
        self.asideReason = asideReason
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.isNew = isNew
    }
}

/// A capture: readings of a connection's statistics views over a window,
/// compared to find what ran in it. Only Postgres's own counters are read.
public struct Capture: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case running
        case finished
        case cancelled
        case failed
    }

    /// How the capture reads: `pg_stat_statements` deltas, or sampling
    /// `pg_stat_activity` once a second (partial: misses fast queries).
    public enum Mode: String, Codable, Sendable {
        case statements
        case sampling
    }

    public var id: UUID
    public var projectID: UUID
    public var connectionID: UUID
    public var mode: Mode
    public var startedAt: Date
    public var endsAt: Date
    public var finishedAt: Date?
    public var status: Status
    public var readings: Int
    public var missedReadings: Int
    /// Why it failed / was stopped.
    public var message: String?
    /// The headline numbers of a finished capture.
    public var summary: CaptureSummary?
    /// When it finishes, the same capture is scheduled a week after its
    /// start (a scheduled one is `running` with no readings yet).
    public var repeatsWeekly: Bool?

    public init(id: UUID = UUID(), projectID: UUID, connectionID: UUID, mode: Mode, startedAt: Date = Date(), endsAt: Date,
                finishedAt: Date? = nil, status: Status = .running, readings: Int = 0, missedReadings: Int = 0,
                message: String? = nil, summary: CaptureSummary? = nil, repeatsWeekly: Bool? = nil) {
        self.id = id
        self.projectID = projectID
        self.connectionID = connectionID
        self.mode = mode
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.finishedAt = finishedAt
        self.status = status
        self.readings = readings
        self.missedReadings = missedReadings
        self.message = message
        self.summary = summary
        self.repeatsWeekly = repeatsWeekly
    }

    /// Waiting for its start (a weekly repeat): no reading taken yet.
    public var isScheduled: Bool { status == .running && readings == 0 }
}

public struct CaptureSummary: Codable, Hashable, Sendable {
    public var queryShapes: Int
    public var calls: Int64
    /// Total execution time, milliseconds.
    public var totalTimeMs: Double
    /// Share of total time spent in the five most expensive shapes (0…1).
    public var topFiveShare: Double
    /// Database time per hour of the window, milliseconds, oldest first;
    /// nil for an hour without a reading.
    public var hourly: [Double?]
    public var evicted: Int
    public var restarted: Bool
    public var statsReset: Bool

    public init(queryShapes: Int, calls: Int64, totalTimeMs: Double, topFiveShare: Double, hourly: [Double?], evicted: Int,
                restarted: Bool, statsReset: Bool) {
        self.queryShapes = queryShapes
        self.calls = calls
        self.totalTimeMs = totalTimeMs
        self.topFiveShare = topFiveShare
        self.hourly = hourly
        self.evicted = evicted
        self.restarted = restarted
        self.statsReset = statsReset
    }
}

/// One reading of a capture: the counters as they were at `takenAt`.
public struct CaptureReading: Codable, Sendable {
    public struct StatementStat: Codable, Hashable, Sendable {
        public var queryID: Int64
        public var userID: UInt32
        public var databaseID: UInt32
        public var query: String
        public var calls: Int64
        public var totalExecTimeMs: Double
        public var rows: Int64
        public var sharedBlocksHit: Int64
        public var sharedBlocksRead: Int64
        public var blockReadTimeMs: Double?

        public init(queryID: Int64, userID: UInt32, databaseID: UInt32, query: String, calls: Int64, totalExecTimeMs: Double,
                    rows: Int64, sharedBlocksHit: Int64, sharedBlocksRead: Int64, blockReadTimeMs: Double? = nil) {
            self.queryID = queryID
            self.userID = userID
            self.databaseID = databaseID
            self.query = query
            self.calls = calls
            self.totalExecTimeMs = totalExecTimeMs
            self.rows = rows
            self.sharedBlocksHit = sharedBlocksHit
            self.sharedBlocksRead = sharedBlocksRead
            self.blockReadTimeMs = blockReadTimeMs
        }
    }

    public struct TableStat: Codable, Hashable, Sendable {
        public var schema: String
        public var name: String
        public var seqScan: Int64
        public var seqTupRead: Int64
        public var idxScan: Int64?
        public var liveTuples: Int64
        public var deadTuples: Int64
        public var modsSinceAnalyze: Int64
        public var lastAutovacuum: Date?
        public var lastAutoanalyze: Date?
        public var lastAnalyze: Date?

        public init(schema: String, name: String, seqScan: Int64, seqTupRead: Int64, idxScan: Int64?, liveTuples: Int64, deadTuples: Int64,
                    modsSinceAnalyze: Int64, lastAutovacuum: Date?, lastAutoanalyze: Date?, lastAnalyze: Date?) {
            self.schema = schema
            self.name = name
            self.seqScan = seqScan
            self.seqTupRead = seqTupRead
            self.idxScan = idxScan
            self.liveTuples = liveTuples
            self.deadTuples = deadTuples
            self.modsSinceAnalyze = modsSinceAnalyze
            self.lastAutovacuum = lastAutovacuum
            self.lastAutoanalyze = lastAutoanalyze
            self.lastAnalyze = lastAnalyze
        }
    }

    public struct IndexStat: Codable, Hashable, Sendable {
        public var schema: String
        public var table: String
        public var name: String
        public var idxScan: Int64
        public var sizeBytes: Int64

        public init(schema: String, table: String, name: String, idxScan: Int64, sizeBytes: Int64) {
            self.schema = schema
            self.table = table
            self.name = name
            self.idxScan = idxScan
            self.sizeBytes = sizeBytes
        }
    }

    public var takenAt: Date
    /// `pg_postmaster_start_time()`: a change between readings = restart.
    public var serverStartedAt: Date?
    /// `pg_stat_statements_info.stats_reset` (PG14+).
    public var statementsResetAt: Date?
    /// `pg_stat_statements_info.dealloc`: entries evicted so far.
    public var deallocations: Int64?
    public var statements: [StatementStat]
    public var tables: [TableStat]
    public var indexes: [IndexStat]

    public init(takenAt: Date, serverStartedAt: Date?, statementsResetAt: Date?, deallocations: Int64?,
                statements: [StatementStat], tables: [TableStat], indexes: [IndexStat]) {
        self.takenAt = takenAt
        self.serverStartedAt = serverStartedAt
        self.statementsResetAt = statementsResetAt
        self.deallocations = deallocations
        self.statements = statements
        self.tables = tables
        self.indexes = indexes
    }
}
