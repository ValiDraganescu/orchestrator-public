import Foundation

/// Findings about tables (structural: the latest statistics are enough).
///
/// - `bloat/<schema.table>`: dead tuples ≥ 20% of the table and ≥ 10k of
///   them. ≥ 50% high, ≥ 30% medium, else low. Covers stalled autovacuum
///   too: the evidence says when autovacuum last finished a pass and
///   whether an old open transaction holds back what vacuum may remove.
/// - `stats/stale/<schema.table>`: rows changed since the last ANALYZE ≥
///   20% of the live rows and ≥ 10k. Info; low once every row changed.
enum TableAnalyzers {
    static func bloat(_ input: FindingsInput) -> [DatabaseFinding] {
        input.tables.sorted { ($0.schema, $0.name) < ($1.schema, $1.name) }.compactMap { t in
            let total = t.liveTuples + t.deadTuples
            guard total > 0, t.deadTuples >= 10_000 else { return nil }
            let ratio = Double(t.deadTuples) / Double(total)
            guard ratio >= 0.2 else { return nil }
            let qualified = FindingText.qualified(t.schema, t.name)
            let lastVacuum = FindingText.since(t.lastAutovacuum, now: input.now)
            let size = input.catalog?.table(t.schema, t.name)?.sizeBytes
            var evidence = "Dead tuples are \(FindingText.percent(ratio)) of \(qualified) "
                + "(\(FindingText.compact(t.deadTuples)) dead, \(FindingText.compact(t.liveTuples)) live)"
            if let last = t.lastAutovacuum {
                evidence += input.now.timeIntervalSince(last) >= 86_400
                    ? " and autovacuum last finished a pass \(lastVacuum) ago."
                    : "; autovacuum last finished a pass \(lastVacuum) ago, and the dead rows came back or weren't removable."
            } else {
                evidence += " and autovacuum has not finished a pass on it since the statistics were reset."
            }
            if let age = input.catalog?.oldestTransactionAge, age >= 3_600 {
                evidence += " A transaction has been open for \(FindingText.age(age)), which holds back what vacuum may remove."
            }
            var stats: [DatabaseFinding.Stat] = [
                .init("Dead rows", FindingText.compact(t.deadTuples)),
                .init("Live rows", FindingText.compact(t.liveTuples)),
                .init("Last autovacuum", lastVacuum),
            ]
            if let size { stats.append(.init("Wasted", "≈ " + FindingText.bytes(Int64(Double(size) * ratio)))) }
            return input.finding(
                "bloat/\(qualified)", ratio >= 0.5 ? .high : ratio >= 0.3 ? .medium : .low, .bloat,
                title: "\(t.name) is \(FindingText.percent(ratio)) dead rows",
                summary: t.lastAutovacuum == nil ? "autovacuum hasn't finished a pass" : "autovacuum last ran \(lastVacuum) ago",
                stats: stats, evidence: evidence,
                direction: "Look at this table's autovacuum settings (autovacuum_vacuum_scale_factor, cost limits) and at what keeps "
                    + "transactions open (sessions idle in transaction, long reports, abandoned replication slots).",
                checkSQL: "SELECT n_live_tup, n_dead_tup, last_autovacuum, last_vacuum\n  FROM pg_stat_user_tables\n WHERE schemaname = "
                    + "\(FindingText.literal(t.schema)) AND relname = \(FindingText.literal(t.name));\n\n"
                    + "SELECT pid, state, now() - xact_start AS open_for\n  FROM pg_stat_activity\n WHERE xact_start IS NOT NULL\n ORDER BY xact_start\n LIMIT 5;")
        }
    }

    static func staleStatistics(_ input: FindingsInput) -> [DatabaseFinding] {
        input.tables.sorted { ($0.schema, $0.name) < ($1.schema, $1.name) }.compactMap { t in
            guard t.modsSinceAnalyze >= 10_000 else { return nil }
            let ratio = Double(t.modsSinceAnalyze) / Double(max(t.liveTuples, 1))
            guard ratio >= 0.2 else { return nil }
            let qualified = FindingText.qualified(t.schema, t.name)
            let last = [t.lastAnalyze, t.lastAutoanalyze].compactMap { $0 }.max()
            let since = FindingText.since(last, now: input.now)
            let when = last == nil ? "ANALYZE has not run on it since the statistics were reset" : "ANALYZE last ran \(since) ago"
            return input.finding(
                "stats/stale/\(qualified)", ratio >= 1 ? .low : .info, .stats,
                title: "Statistics on \(t.name) are stale",
                summary: "\(FindingText.percent(min(ratio, 9.99))) of rows changed since the last ANALYZE",
                stats: [.init("Last analyze", since),
                        .init("Rows changed", FindingText.compact(t.modsSinceAnalyze)),
                        .init("Live rows", FindingText.compact(t.liveTuples)),
                        .init("Threshold", "10%")],
                evidence: "\(when), and \(FindingText.compact(t.modsSinceAnalyze)) rows of \(qualified) changed since "
                    + "(\(FindingText.percent(ratio)) of its \(FindingText.compact(t.liveTuples)) live rows). The planner's row estimates "
                    + "for it come from the older picture.",
                direction: "Look at autovacuum_analyze_scale_factor and autovacuum_analyze_threshold for large tables, and at whether "
                    + "autovacuum gets to this table at all (its last_autoanalyze).",
                checkSQL: "SELECT last_analyze, last_autoanalyze, n_mod_since_analyze, n_live_tup\n  FROM pg_stat_user_tables\n WHERE schemaname = "
                    + "\(FindingText.literal(t.schema)) AND relname = \(FindingText.literal(t.name));")
        }
    }
}
