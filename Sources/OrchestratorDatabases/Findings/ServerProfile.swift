import Foundation

/// Reads typed values out of a text result (the simple query protocol
/// returns every value as text). Postgres booleans are `t` / `f`.
struct ResultRows {
    var result: StatementResult

    init(_ result: StatementResult) { self.result = result }

    var count: Int { result.rows.count }

    func string(_ row: Int, _ col: Int) -> String? {
        guard row < result.rows.count, col < result.rows[row].count else { return nil }
        return result.rows[row][col]
    }

    func int64(_ row: Int, _ col: Int) -> Int64? {
        guard let s = string(row, col) else { return nil }
        if let i = Int64(s) { return i }
        // numeric / float columns that happen to be whole (`12.0`).
        return Double(s).map { Int64($0) }
    }

    func double(_ row: Int, _ col: Int) -> Double? {
        string(row, col).flatMap(Double.init)
    }

    func bool(_ row: Int, _ col: Int) -> Bool? {
        switch string(row, col) {
        case "t", "true", "on": return true
        case "f", "false", "off": return false
        default: return nil
        }
    }

    /// An `extract(epoch FROM …)` column.
    func date(_ row: Int, _ col: Int) -> Date? {
        double(row, col).map { Date(timeIntervalSince1970: $0) }
    }

    /// A `string_agg(…, chr(31))` column, empty entries kept.
    func list(_ row: Int, _ col: Int) -> [String] {
        guard let s = string(row, col), !s.isEmpty else { return [] }
        return s.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
    }
}

/// What a connection's server is and lets us read: version, primary or
/// replica, pg_stat_statements, the role's privileges, settings that
/// change what a capture can see. One small read (`ServerProfile.sql`)
/// plus a count of pg_stat_statements when it is usable.
public struct ServerProfile: Codable, Hashable, Sendable {
    /// `server_version_num` (`170002`).
    public var versionNumber: Int
    public var isReplica: Bool
    /// `pg_extension.extversion`; nil = `CREATE EXTENSION` never ran here.
    public var statementsExtensionVersion: String?
    /// The library is loaded (`shared_preload_libraries`): its
    /// `pg_stat_statements.max` setting exists.
    public var statementsLibraryLoaded: Bool
    /// The view answered (extension created + library loaded).
    public var statementsReadable: Bool
    public var statementsMax: Int?
    /// Entries in the view now (every database of the server).
    public var statementsUsed: Int?
    /// Entries whose text this role can't read (`<insufficient privilege>`).
    public var insufficientPrivilegeCount: Int?
    public var trackIOTiming: Bool
    public var isSuperuser: Bool
    public var readsAllStats: Bool
    public var serverStartedAt: Date?
    /// `pg_stat_database.stats_reset` of this database.
    public var statsResetAt: Date?
    public var user: String
    public var database: String
    /// `compute_query_id` (PG14+): `pg_stat_activity.query_id` is filled.
    public var computesQueryID: Bool

    public init(versionNumber: Int, isReplica: Bool, statementsExtensionVersion: String?, statementsLibraryLoaded: Bool,
                statementsReadable: Bool, statementsMax: Int?, statementsUsed: Int?, insufficientPrivilegeCount: Int?,
                trackIOTiming: Bool, isSuperuser: Bool, readsAllStats: Bool, serverStartedAt: Date?, statsResetAt: Date?,
                user: String, database: String, computesQueryID: Bool) {
        self.versionNumber = versionNumber
        self.isReplica = isReplica
        self.statementsExtensionVersion = statementsExtensionVersion
        self.statementsLibraryLoaded = statementsLibraryLoaded
        self.statementsReadable = statementsReadable
        self.statementsMax = statementsMax
        self.statementsUsed = statementsUsed
        self.insufficientPrivilegeCount = insufficientPrivilegeCount
        self.trackIOTiming = trackIOTiming
        self.isSuperuser = isSuperuser
        self.readsAllStats = readsAllStats
        self.serverStartedAt = serverStartedAt
        self.statsResetAt = statsResetAt
        self.user = user
        self.database = database
        self.computesQueryID = computesQueryID
    }

    /// `17` from `170002`, `9.6`-era numbers as `9`.
    public var majorVersion: Int { versionNumber / 10_000 }

    /// Captures read `pg_stat_statements` deltas; otherwise they sample
    /// `pg_stat_activity`.
    public var captureMode: Capture.Mode { statementsReadable ? .statements : .sampling }

    /// `EXPLAIN (GENERIC_PLAN)` exists (PG16+).
    public var hasGenericPlans: Bool { versionNumber >= 160_000 }

    /// Every query's text is readable by this role.
    public var readsAllQueryText: Bool { isSuperuser || readsAllStats }

    // MARK: - Reading it

    /// Facts every role can read (no superuser-only settings).
    static let sql = """
        SELECT current_setting('server_version_num')::int,
               pg_is_in_recovery(),
               (SELECT extversion FROM pg_extension WHERE extname = 'pg_stat_statements'),
               current_setting('pg_stat_statements.max', true),
               current_setting('track_io_timing'),
               coalesce((SELECT rolsuper FROM pg_roles WHERE rolname = current_user), false),
               pg_has_role(current_user, 'pg_read_all_stats', 'MEMBER'),
               extract(epoch FROM pg_postmaster_start_time())::float8,
               (SELECT extract(epoch FROM stats_reset)::float8 FROM pg_stat_database WHERE datname = current_database()),
               current_user,
               current_database(),
               current_setting('compute_query_id', true)
        """

    /// The entries of pg_stat_statements and how many hide their text.
    static let statementsCountSQL = """
        SELECT count(*)::bigint, count(*) FILTER (WHERE query = '<insufficient privilege>' OR queryid IS NULL)::bigint
          FROM pg_stat_statements
        """

    /// Parses `sql`'s one row; the statements fields come from
    /// `statementsCountSQL` (nil when that read failed: the view isn't
    /// usable).
    static func parse(_ result: StatementResult, statementsCount: StatementResult?) throws -> ServerProfile {
        let r = ResultRows(result)
        guard r.count == 1, let version = r.int64(0, 0) else {
            throw DatabaseClientError("Unexpected answer reading the server's settings.")
        }
        let maxSetting = r.string(0, 3)
        let counts = statementsCount.map(ResultRows.init)
        let computeQueryID = r.string(0, 11)
        return ServerProfile(
            versionNumber: Int(version),
            isReplica: r.bool(0, 1) ?? false,
            statementsExtensionVersion: r.string(0, 2),
            statementsLibraryLoaded: maxSetting != nil && maxSetting != "",
            statementsReadable: counts != nil,
            statementsMax: maxSetting.flatMap { Int($0) },
            statementsUsed: counts?.int64(0, 0).map(Int.init),
            insufficientPrivilegeCount: counts?.int64(0, 1).map(Int.init),
            trackIOTiming: r.bool(0, 4) ?? false,
            isSuperuser: r.bool(0, 5) ?? false,
            readsAllStats: r.bool(0, 6) ?? false,
            serverStartedAt: r.date(0, 7),
            statsResetAt: r.date(0, 8),
            user: r.string(0, 9) ?? "",
            database: r.string(0, 10) ?? "",
            computesQueryID: computeQueryID == "on" || computeQueryID == "auto" || computeQueryID == "regress")
    }

    /// The label findings carry for the server they were seen on:
    /// `prod primary`, `staging replica`, `local` (a local primary needs
    /// no role).
    public static func seenOnLabel(_ connection: DatabaseConnection, isReplica: Bool?) -> String {
        let env = connection.environment.title.lowercased()
        switch (connection.environment, isReplica) {
        case (_, true?): return env + " replica"
        case (.local, _): return env
        case (_, false?): return env + " primary"
        case (_, nil): return env
        }
    }
}
