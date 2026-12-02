import Foundation

/// The fallback when pg_stat_statements can't be read: `pg_stat_activity`
/// sampled once a second, accumulated into the same counters a reading
/// stores (`CaptureReading.StatementStat`), so deltas and analyzers work
/// unchanged. Partial by nature: a query faster than the interval is
/// mostly missed, `calls` counts executions seen, and time is samples ×
/// interval. Rows and blocks aren't known (0).
///
/// Shapes are keyed by `query_id` when the server computes one (PG14+,
/// `compute_query_id`), else by a hash of the text with literals replaced
/// by `$n`.
struct ActivitySampler {
    struct Sample: Hashable {
        var pid: Int64
        var queryID: Int64?
        var queryStart: Date?
        var query: String
        var userID: UInt32
    }

    private(set) var statements: [StatementKey: CaptureReading.StatementStat] = [:]
    /// The executions active in the previous sample: (pid, query_start).
    private var active: Set<String> = []

    /// Continues from a capture's last reading (relaunch), so the
    /// counters keep growing.
    init(seed: [CaptureReading.StatementStat] = []) {
        for s in seed { statements[StatementKey(s)] = s }
    }

    var snapshot: [CaptureReading.StatementStat] {
        statements.values.sorted { $0.queryID < $1.queryID }
    }

    mutating func add(_ samples: [Sample], intervalMs: Double) {
        var now: Set<String> = []
        for s in samples {
            let text = s.queryID == nil ? Self.normalize(s.query) : s.query
            let queryID = s.queryID.flatMap { $0 == 0 ? nil : $0 } ?? Self.fingerprint(Self.normalize(s.query))
            var stat = CaptureReading.StatementStat(queryID: queryID, userID: s.userID, databaseID: 0, query: text, calls: 0,
                                                    totalExecTimeMs: 0, rows: 0, sharedBlocksHit: 0, sharedBlocksRead: 0)
            let key = StatementKey(stat)
            if let existing = statements[key] { stat = existing }
            if stat.query.isEmpty { stat.query = text }
            let execution = "\(s.pid)/\(s.queryStart?.timeIntervalSince1970 ?? 0)"
            now.insert(execution)
            if !active.contains(execution) { stat.calls += 1 }
            stat.totalExecTimeMs += intervalMs
            statements[key] = stat
        }
        active = now
    }

    static func sql(_ profile: ServerProfile) -> String {
        let queryID = profile.versionNumber >= 140_000 ? "query_id" : "NULL::bigint"
        return """
            SELECT pid, \(queryID), extract(epoch FROM query_start)::float8, left(query, \(ReadingQueries.queryTextLimit)), usesysid
              FROM pg_stat_activity
             WHERE state = 'active' AND pid <> pg_backend_pid() AND datname = current_database() AND backend_type = 'client backend'
            """
    }

    static func parse(_ result: StatementResult) -> [Sample] {
        let r = ResultRows(result)
        return (0..<r.count).compactMap { row in
            guard let pid = r.int64(row, 0), let query = r.string(row, 3), !query.isEmpty else { return nil }
            return Sample(pid: pid, queryID: r.int64(row, 1), queryStart: r.date(row, 2), query: query,
                          userID: UInt32(clamping: r.int64(row, 4) ?? 0))
        }
    }

    /// Literals → `$n` (numbered in order), whitespace collapsed:
    /// `WHERE id = 42 AND name = 'x'` → `WHERE id = $1 AND name = $2`.
    static func normalize(_ query: String) -> String {
        var n = 0
        func next() -> String { n += 1; return "$\(n)" }
        var out = ""
        var chars = Array(query)
        if chars.last == ";" { chars.removeLast() }
        var i = 0
        var lastWasSpace = false
        while i < chars.count {
            let c = chars[i]
            if c == "'" {
                i += 1
                while i < chars.count {
                    if chars[i] == "'" {
                        if i + 1 < chars.count, chars[i + 1] == "'" { i += 2; continue }
                        break
                    }
                    i += 1
                }
                i += 1
                out += next()
                lastWasSpace = false
                continue
            }
            if c.isNumber, !(out.last.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" } ?? false) {
                while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
                out += next()
                lastWasSpace = false
                continue
            }
            if c.isWhitespace {
                if !lastWasSpace, !out.isEmpty { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(c)
                lastWasSpace = false
            }
            i += 1
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// FNV-1a 64 of the normalized text, as a stable pseudo query id.
    static func fingerprint(_ text: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int64(bitPattern: hash)
    }
}

/// When readings are due. Hourly slots count from the capture's start
/// (slot k at start + k h); the final reading is at `endsAt`. A slot that
/// passed with no reading (the Mac slept, the app wasn't running) is
/// missed, and the next reading covers it.
enum CaptureSchedule {
    static func slot(_ date: Date, start: Date, hour: TimeInterval) -> Int {
        max(0, Int(floor(date.timeIntervalSince(start) / hour)))
    }

    /// The next hourly reading after `last`, never past `end`.
    static func nextReading(start: Date, end: Date, last: Date, hour: TimeInterval) -> Date {
        min(end, start.addingTimeInterval(Double(slot(last, start: start, hour: hour) + 1) * hour))
    }

    /// Slots skipped between the reading at `last` and one taken `now`.
    /// `final`: the reading at the end, which is the last slot.
    static func missed(start: Date, end: Date, last: Date, now: Date, hour: TimeInterval, final: Bool) -> Int {
        let lastSlot = slot(last, start: start, hour: hour)
        let nowSlot = final
            ? max(1, Int((end.timeIntervalSince(start) / hour).rounded(.up)))
            : slot(now, start: start, hour: hour)
        return max(0, nowSlot - lastSlot - 1)
    }

    /// A weekly repeat's next start: a week after `start`, moved on by
    /// whole weeks until it is not in the past.
    static func nextWeekly(after start: Date, now: Date) -> Date {
        var next = start.addingTimeInterval(7 * 86_400)
        while next < now { next = next.addingTimeInterval(7 * 86_400) }
        return next
    }
}
