import Foundation

/// What ran in a capture's window: the differences between consecutive
/// readings, summed. Postgres's counters only grow, except when
///
/// - the server restarted (`serverStartedAt` moved): every counter starts
///   again from zero,
/// - statistics were reset (`statementsResetAt` moved, or one entry /
///   table counter went down after `pg_stat_reset*`),
/// - pg_stat_statements evicted an entry to make room (`dealloc` grew): the
///   shape disappears, and if it comes back it starts from zero.
///
/// In each of those cases the later value is what ran since the event, so
/// it counts whole; nothing is ever negative. The events are flagged in
/// the summary (`restarted`, `statsReset`, `evicted`) because what ran
/// between the earlier reading and the event is lost.
public struct CaptureWindow: Sendable {
    public struct Statement: Sendable, Hashable {
        public var queryID: Int64
        public var userID: UInt32
        public var query: String
        public var calls: Int64
        public var totalTimeMs: Double
        public var rows: Int64
        public var blocksHit: Int64
        public var blocksRead: Int64
        public var blockReadTimeMs: Double?

        public var meanMs: Double { calls > 0 ? totalTimeMs / Double(calls) : 0 }
    }

    public struct Table: Sendable, Hashable {
        public var schema: String
        public var name: String
        public var seqScan: Int64
        public var seqTupRead: Int64
        public var idxScan: Int64
    }

    public struct Index: Sendable, Hashable {
        public var schema: String
        public var table: String
        public var name: String
        public var idxScan: Int64
    }

    public var start: Date
    public var end: Date
    /// The span the readings cover (first → last reading).
    public var covered: TimeInterval
    public var readings: Int
    /// Shapes that ran in the window, most total time first.
    public var statements: [Statement]
    public var tables: [Table]
    public var indexes: [Index]
    /// The last reading: current sizes, tuples, vacuum times.
    public var latest: CaptureReading
    public var hourly: [Double?]
    public var evicted: Int
    public var restarted: Bool
    public var statsReset: Bool

    public var totalTimeMs: Double { statements.reduce(0) { $0 + $1.totalTimeMs } }
    public var calls: Int64 { statements.reduce(0) { $0 + $1.calls } }

    /// Per day, from a count over the covered span.
    public func perDay(_ n: Int64) -> Double {
        covered > 0 ? Double(n) * 86_400 / covered : Double(n)
    }

    public func share(_ s: Statement) -> Double {
        let total = totalTimeMs
        return total > 0 ? s.totalTimeMs / total : 0
    }

    public func summary() -> CaptureSummary {
        let total = totalTimeMs
        let top = statements.prefix(5).reduce(0) { $0 + $1.totalTimeMs }
        return CaptureSummary(queryShapes: statements.count, calls: calls, totalTimeMs: total,
                              topFiveShare: total > 0 ? top / total : 0, hourly: hourly, evicted: evicted,
                              restarted: restarted, statsReset: statsReset)
    }

    public func table(_ schema: String, _ name: String) -> Table? {
        tables.first { $0.schema == schema && $0.name == name }
    }
}

public enum CaptureDeltas {
    /// The window of a capture from its readings (oldest first), or nil
    /// with fewer than two readings. `start` / `end` frame the hourly
    /// buckets (`ceil((end - start) / 1 h)` of them).
    public static func window(_ readings: [CaptureReading], start: Date, end: Date) -> CaptureWindow? {
        let readings = readings.sorted { $0.takenAt < $1.takenAt }
        guard readings.count >= 2, let first = readings.first, let last = readings.last else { return nil }

        var texts: [StatementKey: String] = [:]
        for r in readings {
            for s in r.statements where !s.query.isEmpty && texts[StatementKey(s)] == nil {
                texts[StatementKey(s)] = s.query
            }
        }

        var statements: [StatementKey: CaptureWindow.Statement] = [:]
        var tables: [String: CaptureWindow.Table] = [:]
        var indexes: [String: CaptureWindow.Index] = [:]
        var evicted = 0
        var restarted = false
        var statsReset = false
        let hours = max(1, Int((end.timeIntervalSince(start) / 3_600).rounded(.up)))
        var hourly = [Double?](repeating: nil, count: hours)

        for (a, b) in zip(readings, readings.dropFirst()) {
            let restart = a.serverStartedAt != nil && b.serverStartedAt != nil && a.serverStartedAt != b.serverStartedAt
            let reset = a.statementsResetAt != b.statementsResetAt && b.statementsResetAt != nil && a.statementsResetAt != nil
            restarted = restarted || restart
            statsReset = statsReset || reset
            // Counters seen after a restart / reset are all new.
            let fromZero = restart || reset

            let before = Dictionary(a.statements.map { (StatementKey($0), $0) }, uniquingKeysWith: { x, _ in x })
            let afterKeys = Set(b.statements.map(StatementKey.init))
            var pairTime = 0.0
            for s in b.statements {
                let key = StatementKey(s)
                let old = fromZero ? nil : before[key]
                // A shape whose counters went down was reset or evicted and
                // re-added: what it shows now is all new.
                let base = old.flatMap { $0.calls <= s.calls && $0.totalExecTimeMs <= s.totalExecTimeMs ? $0 : nil }
                let calls = s.calls - (base?.calls ?? 0)
                let time = max(0, s.totalExecTimeMs - (base?.totalExecTimeMs ?? 0))
                guard calls > 0 || time > 0 else { continue }
                var acc = statements[key] ?? CaptureWindow.Statement(
                    queryID: s.queryID, userID: s.userID, query: texts[key] ?? "", calls: 0, totalTimeMs: 0, rows: 0,
                    blocksHit: 0, blocksRead: 0, blockReadTimeMs: nil)
                acc.calls += calls
                acc.totalTimeMs += time
                acc.rows += max(0, s.rows - (base?.rows ?? 0))
                acc.blocksHit += max(0, s.sharedBlocksHit - (base?.sharedBlocksHit ?? 0))
                acc.blocksRead += max(0, s.sharedBlocksRead - (base?.sharedBlocksRead ?? 0))
                if let t = s.blockReadTimeMs {
                    acc.blockReadTimeMs = (acc.blockReadTimeMs ?? 0) + max(0, t - (base?.blockReadTimeMs ?? 0))
                }
                statements[key] = acc
                pairTime += time
            }

            // Evictions: the server's own count when it has one (PG14+),
            // else the shapes that vanished between two readings.
            if !fromZero {
                if let da = a.deallocations, let db = b.deallocations {
                    evicted += Int(max(0, db - da))
                } else if a.deallocations == nil {
                    evicted += before.keys.filter { !afterKeys.contains($0) }.count
                }
            }

            let tablesBefore = Dictionary(a.tables.map { ($0.schema + "." + $0.name, $0) }, uniquingKeysWith: { x, _ in x })
            for t in b.tables {
                let key = t.schema + "." + t.name
                let old = restart ? nil : tablesBefore[key]
                var acc = tables[key] ?? CaptureWindow.Table(schema: t.schema, name: t.name, seqScan: 0, seqTupRead: 0, idxScan: 0)
                acc.seqScan += counterDelta(old?.seqScan, t.seqScan)
                acc.seqTupRead += counterDelta(old?.seqTupRead, t.seqTupRead)
                acc.idxScan += counterDelta(old?.idxScan ?? nil, t.idxScan ?? 0)
                tables[key] = acc
            }

            let indexesBefore = Dictionary(a.indexes.map { ($0.schema + "." + $0.name, $0) }, uniquingKeysWith: { x, _ in x })
            for i in b.indexes {
                let key = i.schema + "." + i.name
                let old = restart ? nil : indexesBefore[key]
                var acc = indexes[key] ?? CaptureWindow.Index(schema: i.schema, table: i.table, name: i.name, idxScan: 0)
                acc.idxScan += counterDelta(old?.idxScan, i.idxScan)
                indexes[key] = acc
            }

            spread(pairTime, from: a.takenAt, to: b.takenAt, start: start, into: &hourly)
        }

        // An index or table that only exists in the last reading still
        // counts (created during the window, scans since creation).
        return CaptureWindow(
            start: start, end: end, covered: last.takenAt.timeIntervalSince(first.takenAt), readings: readings.count,
            statements: statements.values.sorted { $0.totalTimeMs != $1.totalTimeMs ? $0.totalTimeMs > $1.totalTimeMs : $0.queryID < $1.queryID },
            tables: tables.values.sorted { ($0.schema, $0.name) < ($1.schema, $1.name) },
            indexes: indexes.values.sorted { ($0.schema, $0.name) < ($1.schema, $1.name) },
            latest: last, hourly: hourly, evicted: evicted, restarted: restarted, statsReset: statsReset)
    }

    /// `new - old`, or `new` when the counter went down (reset) or is new.
    static func counterDelta(_ old: Int64?, _ new: Int64) -> Int64 {
        guard let old, old <= new else { return max(0, new) }
        return new - old
    }

    /// Spreads a pair's time over the hours it overlaps, in proportion.
    /// Hours no pair overlapped stay nil (not reached yet, or no reading).
    static func spread(_ ms: Double, from a: Date, to b: Date, start: Date, into hourly: inout [Double?]) {
        let span = b.timeIntervalSince(a)
        guard span > 0, !hourly.isEmpty else { return }
        let firstHour = max(0, Int(floor(a.timeIntervalSince(start) / 3_600)))
        let lastHour = min(hourly.count - 1, Int(floor(max(0, b.timeIntervalSince(start) - 0.001) / 3_600)))
        guard firstHour <= lastHour else { return }
        for h in firstHour...lastHour {
            let hourStart = start.addingTimeInterval(Double(h) * 3_600)
            let hourEnd = hourStart.addingTimeInterval(3_600)
            let overlap = min(b, hourEnd).timeIntervalSince(max(a, hourStart))
            guard overlap > 0 else { continue }
            hourly[h] = (hourly[h] ?? 0) + ms * overlap / span
        }
    }
}
