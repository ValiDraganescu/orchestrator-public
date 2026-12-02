import Foundation

/// A connection's readiness for captures, from its `ServerProfile`. Only
/// a connection that can't be read at all (or a capture already running)
/// blocks: everything else lowers what a capture sees, and says how to
/// fix it in a `request` the operator copies to whoever runs the server.
enum Readiness {
    static func checks(_ p: ServerProfile, connection: DatabaseConnection, now: Date = Date()) -> [ReadinessCheck] {
        var out: [ReadinessCheck] = []
        let db = p.database.isEmpty ? connection.database : p.database

        if p.statementsReadable {
            var detail = "Version \(p.statementsExtensionVersion ?? "?")"
            if let used = p.statementsUsed, let max = p.statementsMax {
                detail += " · \(FindingText.count(used)) of \(FindingText.count(max)) slots used"
            }
            let nearMax = p.statementsUsed.flatMap { used in p.statementsMax.map { Double(used) >= 0.9 * Double($0) } } ?? false
            out.append(ReadinessCheck(
                id: "pg_stat_statements", title: "pg_stat_statements is on", level: nearMax ? .warning : .ok,
                detail: nearMax ? detail + ". Nearly full: rarely-run shapes get evicted between readings." : detail,
                request: nearMax ? """
                    Could you raise pg_stat_statements.max on the server behind \(db)? It holds \(p.statementsMax.map(FindingText.count) ?? "?") \
                    query shapes and is nearly full, so less frequent queries get evicted before we can count them. \
                    Setting pg_stat_statements.max = 10000 in postgresql.conf (it needs a restart) would cover it. Thank you!
                    """ : nil))
        } else {
            let steps = p.statementsLibraryLoaded
                ? "The library is already loaded; it only needs `CREATE EXTENSION pg_stat_statements;` run in the \(db) database (no restart)."
                : "It needs `shared_preload_libraries = 'pg_stat_statements'` in postgresql.conf (a restart), then `CREATE EXTENSION pg_stat_statements;` in the \(db) database."
            out.append(ReadinessCheck(
                id: "pg_stat_statements", title: "pg_stat_statements is off", level: .warning,
                detail: "Captures fall back to sampling pg_stat_activity once a second: partial (fast queries are missed) and the app must stay awake.",
                request: """
                    Could you enable pg_stat_statements on \(db)? \(steps) \
                    It only keeps counters per query shape (calls, time, rows), never parameter values, and its overhead is small. Thank you!
                    """))
        }

        out.append(p.isReplica
            ? ReadinessCheck(id: "primary", title: "This is a replica", level: .warning,
                             detail: "Statistics are per server: a replica only counts its own queries. Unused-index findings are never made from a replica alone.")
            : ReadinessCheck(id: "primary", title: "Primary server", level: .ok))

        if p.readsAllQueryText {
            out.append(ReadinessCheck(id: "query_text", title: "\(p.user) can read every query's text", level: .ok,
                                      detail: p.isSuperuser ? "Superuser" : "Member of pg_read_all_stats"))
        } else {
            let hidden = p.insufficientPrivilegeCount.map { $0 > 0 ? " \(FindingText.count($0)) shapes show it now." : "" } ?? ""
            out.append(ReadinessCheck(
                id: "query_text", title: "\(p.user) can't read other roles' query text", level: .warning,
                detail: "Their queries show as <insufficient privilege>: counted, but they can't be explained or matched to code.\(hidden)",
                request: """
                    Could you grant pg_read_all_stats to \(p.user) on the server behind \(db)? \
                    `GRANT pg_read_all_stats TO \(p.user);` It lets the role read the statistics views (query text included) \
                    without any access to table data. Thank you!
                    """))
        }

        out.append(p.hasGenericPlans
            ? ReadinessCheck(id: "generic_plans", title: "Postgres \(p.majorVersion): generic plans", level: .ok,
                             detail: "Query shapes with $n parameters are explained with EXPLAIN (GENERIC_PLAN).")
            : ReadinessCheck(id: "generic_plans", title: "Postgres \(p.majorVersion): no generic plans", level: .warning,
                             detail: "EXPLAIN (GENERIC_PLAN) is Postgres 16+: shapes with $n parameters can't be explained, so their sequential scans go unseen."))

        if let reset = p.statsResetAt {
            let age = now.timeIntervalSince(reset)
            out.append(ReadinessCheck(id: "stats_reset", title: "Statistics reset \(FindingText.age(age)) ago",
                                      level: age < 86_400 ? .warning : .ok,
                                      detail: age < 86_400 ? "Cumulative counts (index scans since reset) cover less than a day." : nil))
        } else {
            out.append(ReadinessCheck(id: "stats_reset", title: "Statistics never reset", level: .ok,
                                      detail: p.serverStartedAt.map { "Counting since the server started \(FindingText.age(now.timeIntervalSince($0))) ago." }))
        }

        out.append(p.trackIOTiming
            ? ReadinessCheck(id: "track_io_timing", title: "track_io_timing is on", level: .ok)
            : ReadinessCheck(
                id: "track_io_timing", title: "track_io_timing is off", level: .warning,
                detail: "Time spent reading from disk isn't measured per query.",
                request: """
                    Could you turn on track_io_timing on the server behind \(db)? \
                    `ALTER SYSTEM SET track_io_timing = on; SELECT pg_reload_conf();` (no restart). \
                    It measures time spent reading blocks per query; the overhead is small on most platforms (pg_test_timing shows it). Thank you!
                    """))
        return out
    }

    /// The check that blocks when the connection can't be read.
    static func unreachable(_ error: Error) -> ReadinessCheck {
        ReadinessCheck(id: "connection", title: "Can't read the server", level: .blocking, detail: error.localizedDescription)
    }
}
