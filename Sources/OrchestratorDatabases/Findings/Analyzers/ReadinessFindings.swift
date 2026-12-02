import Foundation

/// What a capture couldn't see, as findings (category `readiness`), so a
/// copied list says how complete it is. The same facts drive
/// `Readiness.checks` (with the request text for the server's owner).
///
/// - `readiness/pg-stat-statements-off` (info): query findings came from
///   sampling pg_stat_activity.
/// - `readiness/insufficient-privilege` (low): shapes whose text shows
///   `<insufficient privilege>`.
/// - `readiness/statements-near-max` (low): ≥ 90% of
///   `pg_stat_statements.max` used, or entries were evicted in the window.
/// - `readiness/track-io-timing-off` (info).
/// - `readiness/replica` (info): the statistics are this replica's own.
enum ReadinessFindings {
    static func findings(_ input: FindingsInput) -> [DatabaseFinding] {
        guard let p = input.profile else { return [] }
        var out: [DatabaseFinding] = []
        if !p.statementsReadable {
            out.append(input.finding(
                "readiness/pg-stat-statements-off", .info, .readiness,
                title: "pg_stat_statements is off",
                summary: "query findings come from sampling pg_stat_activity (partial)",
                stats: [.init("Extension", p.statementsExtensionVersion ?? "not created"),
                        .init("Library loaded", p.statementsLibraryLoaded ? "yes" : "no"),
                        .init("Postgres", String(p.majorVersion)),
                        .init("Mode", "sampling")],
                evidence: "pg_stat_statements can't be read on this database"
                    + (p.statementsLibraryLoaded ? " (the library is loaded but CREATE EXTENSION hasn't run here)." : " (it isn't in shared_preload_libraries).")
                    + " Query shapes were sampled from pg_stat_activity once a second instead: queries faster than that are mostly missed and times are estimates.",
                direction: "The readiness checks in Findings have the request to send to whoever runs the server.",
                checkSQL: "SELECT extversion FROM pg_extension WHERE extname = 'pg_stat_statements';\n\nSHOW pg_stat_statements.max;"))
        }
        if let hidden = p.insufficientPrivilegeCount, hidden > 0, !p.readsAllQueryText {
            out.append(input.finding(
                "readiness/insufficient-privilege", .low, .readiness,
                title: "\(FindingText.count(hidden)) query shapes hide their text",
                summary: "\(p.user) can't read other roles' query text",
                stats: [.init("Hidden shapes", FindingText.count(hidden)),
                        .init("Role", p.user),
                        .init("pg_read_all_stats", "no"),
                        .init("Superuser", "no")],
                evidence: "\(FindingText.count(hidden)) entries of pg_stat_statements show <insufficient privilege> instead of their text: "
                    + "they ran as other roles. Their time counts in the totals, but they can't be explained or matched to code.",
                direction: "The readiness checks have the request (membership in pg_read_all_stats for \(p.user)).",
                checkSQL: "SELECT count(*) FILTER (WHERE query = '<insufficient privilege>'), count(*)\n  FROM pg_stat_statements;"))
        }
        if p.statementsReadable, let max = p.statementsMax, max > 0 {
            let used = p.statementsUsed ?? 0
            let evicted = input.window?.evicted ?? 0
            if Double(used) >= 0.9 * Double(max) || evicted > 0 {
                out.append(input.finding(
                    "readiness/statements-near-max", .low, .readiness,
                    title: "pg_stat_statements is near its limit",
                    summary: "\(FindingText.count(used)) of \(FindingText.count(max)) slots used" + (evicted > 0 ? " · \(FindingText.count(evicted)) evicted" : ""),
                    stats: [.init("Slots used", FindingText.count(used)),
                            .init("pg_stat_statements.max", FindingText.count(max)),
                            .init("Evicted (window)", FindingText.count(evicted)),
                            .init("Postgres", String(p.majorVersion))],
                    evidence: "pg_stat_statements keeps at most \(FindingText.count(max)) shapes and holds \(FindingText.count(used)). "
                        + "When it is full it evicts the least-used ones, so rare shapes lose their counts between readings"
                        + (evicted > 0 ? " (\(FindingText.count(evicted)) evictions in this window)." : "."),
                    direction: "A higher pg_stat_statements.max (it needs a restart), or many near-identical shapes from code that builds "
                        + "SQL with inline values or IN lists of varying length.",
                    checkSQL: p.versionNumber >= 140_000
                        ? "SELECT dealloc, stats_reset FROM pg_stat_statements_info;\n\nSELECT count(*) FROM pg_stat_statements;"
                        : "SELECT count(*) FROM pg_stat_statements;\n\nSHOW pg_stat_statements.max;"))
            }
        }
        if !p.trackIOTiming {
            out.append(input.finding(
                "readiness/track-io-timing-off", .info, .readiness,
                title: "track_io_timing is off",
                summary: "time spent reading from disk isn't measured",
                stats: [.init("track_io_timing", "off"), .init("Postgres", String(p.majorVersion))],
                evidence: "With track_io_timing off, pg_stat_statements can't tell how much of a shape's time went to reading blocks from "
                    + "disk, so a slow query can't be told apart from a cold cache.",
                direction: "The readiness checks have the request (track_io_timing = on, a reload).",
                checkSQL: "SHOW track_io_timing;"))
        }
        if p.isReplica {
            out.append(input.finding(
                "readiness/replica", .info, .readiness,
                title: "Statistics are this replica's own",
                summary: "the primary's traffic isn't in them",
                stats: [.init("Role", "replica"), .init("Postgres", String(p.majorVersion))],
                evidence: "This connection is a replica (pg_is_in_recovery() is true). Its pg_stat_statements and scan counters only "
                    + "count queries that ran on it. Unused-index findings are never made from a replica alone.",
                direction: "A capture of the primary sees the writes and the rest of the reads.",
                checkSQL: "SELECT pg_is_in_recovery();"))
        }
        return out
    }
}
