import Foundation
import OrchestratorCore

// The CVE List poller (spec §6). One `poll()` fetches `deltaLog.json` with
// `If-None-Match`, applies every batch newer than the cursor oldest first
// (records fetched from `githubLink`, 16 at a time), and advances the cursor
// to the batch's `fetchTime` in the same transaction as the upserts. The
// cursor is `feed_state(cveList).cursor`; the first run starts 7 days back.
// 429 / 5xx / offline back off exponentially to 30 min (`nextDelay`); the
// caller (the store's scheduler) sleeps that long before the next poll.

public actor CVEFeed {
    public static let deltaLogURL = URL(string: "https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/deltaLog.json")!
    public static let recordServiceURL = URL(string: "https://cveawg.mitre.org/api/cve/")!
    /// The spec's defaults.
    public static let pollInterval: TimeInterval = 5 * 60
    public static let initialLookback: TimeInterval = 7 * 24 * 3600
    public static let windowLength: TimeInterval = 30 * 24 * 3600
    public static let minimumBackoff: TimeInterval = 30
    public static let maximumBackoff: TimeInterval = 30 * 60
    public static let recordConcurrency = 16

    public struct PassResult: Sendable, Equatable {
        /// CVE ids upserted in this pass (new and updated), in apply order.
        public var changedIDs: [String]
        public var batchesApplied: Int
        /// The deltaLog's ETag matched: nothing to do.
        public var notModified: Bool
        /// The cursor had fallen out of the 30-day window and was reset to
        /// now − 7 days (a Doctor warning).
        public var windowReset: Bool
        /// Set when the pass stopped on an error; the cursor stays where the
        /// last good batch left it.
        public var error: String?
        /// How long to wait before the next poll.
        public var nextDelay: TimeInterval
    }

    public enum FeedError: Error, LocalizedError {
        case http(Int, URL)
        case badDeltaLog(String)
        public var errorDescription: String? {
            switch self {
            case .http(let code, let url): return "HTTP \(code) from \(url.host ?? url.absoluteString)"
            case .badDeltaLog(let why): return "deltaLog.json: \(why)"
            }
        }
    }

    let database: SecurityDatabase
    let fetcher: HTTPFetching
    let deltaLogURL: URL
    let now: @Sendable () -> Date
    /// Consecutive failed passes, for the backoff.
    private(set) var failures = 0

    public init(database: SecurityDatabase, fetcher: HTTPFetching = URLSessionFetcher(), deltaLogURL: URL = CVEFeed.deltaLogURL,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.fetcher = fetcher
        self.deltaLogURL = deltaLogURL
        self.now = now
    }

    // MARK: One pass

    public func poll() async -> PassResult {
        let start = now()
        var state = database.feedState(.cveList) ?? FeedState(source: .cveList)
        var result = PassResult(changedIDs: [], batchesApplied: 0, notModified: false, windowReset: false, error: nil, nextDelay: Self.pollInterval)

        var cursor = state.cursor.flatMap(CVEDate.parse)
        if cursor == nil {
            cursor = start.addingTimeInterval(-Self.initialLookback)
            state.cursor = CVEDate.format(cursor!)
        }

        do {
            var request = URLRequest(url: deltaLogURL)
            if let etag = state.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await fetcher.fetch(request)
            if response.statusCode == 304 {
                result.notModified = true
                state.lastOKAt = start
                state.lastError = nil
                state.nextDueAt = start.addingTimeInterval(Self.pollInterval)
                try database.putFeedState(state)
                failures = 0
                return result
            }
            guard (200..<300).contains(response.statusCode) else { throw FeedError.http(response.statusCode, deltaLogURL) }
            let etag = response.value(forHTTPHeaderField: "ETag")
            let batches = try Self.parseDeltaLog(data)

            // A cursor older than the oldest batch means the log no longer
            // covers the gap: nothing between can be recovered from here.
            if let oldest = batches.map(\.fetchTime).min(), let c = cursor, c < oldest.addingTimeInterval(-60),
               start.timeIntervalSince(c) > Self.windowLength {
                let reset = start.addingTimeInterval(-Self.initialLookback)
                Log.info("cve-feed: cursor \(CVEDate.format(c)) is outside the deltaLog window; restarting from \(CVEDate.format(reset))")
                cursor = reset
                state.cursor = CVEDate.format(reset)
                result.windowReset = true
            }

            let pending = batches.filter { $0.fetchTime > cursor! }.sorted { $0.fetchTime < $1.fetchTime }
            for batch in pending {
                let records = try await fetchRecords(batch.entries)
                try database.transaction {
                    for record in records { try database.upsert(record, now: now()) }
                    state.cursor = batch.fetchTimeText
                    state.etag = nil   // only a fully applied log keeps its ETag (set below)
                    try database.putFeedState(state)
                }
                result.changedIDs += records.map(\.summary.id)
                result.batchesApplied += 1
            }
            state.etag = etag
            state.lastOKAt = now()
            state.lastError = nil
            state.nextDueAt = now().addingTimeInterval(Self.pollInterval)
            try database.putFeedState(state)
            failures = 0
        } catch {
            failures += 1
            let delay = min(Self.maximumBackoff, Self.minimumBackoff * pow(2, Double(failures - 1)))
            result.error = error.localizedDescription
            result.nextDelay = delay
            state.etag = nil
            state.lastError = error.localizedDescription
            state.nextDueAt = now().addingTimeInterval(delay)
            try? database.putFeedState(state)
            Log.info("cve-feed: pass failed (\(failures)): \(error.localizedDescription); next in \(Int(delay))s")
        }
        return result
    }

    /// Polls, sleeps `nextDelay`, repeats, until cancelled. `onPass` gets
    /// every pass that changed something or failed.
    public func run(onPass: @escaping @Sendable (PassResult) async -> Void) async {
        while !Task.isCancelled {
            let result = await poll()
            if !result.changedIDs.isEmpty || result.error != nil || result.windowReset { await onPass(result) }
            do { try await Task.sleep(nanoseconds: UInt64(result.nextDelay * 1_000_000_000)) } catch { return }
        }
    }

    // MARK: Records

    /// One record from CVE Services (`https://cveawg.mitre.org/api/cve/{id}`).
    public func fetchRecord(id: String) async throws -> CVERecord {
        let url = Self.recordServiceURL.appendingPathComponent(id)
        return try await fetchRecord(url: url)
    }

    func fetchRecord(url: URL) async throws -> CVERecord {
        let (data, response) = try await fetcher.fetch(URLRequest(url: url))
        guard (200..<300).contains(response.statusCode) else { throw FeedError.http(response.statusCode, url) }
        return try CVERecord.decode(data)
    }

    /// The batch's records, 16 at a time, in the batch's order. An HTTP
    /// failure fails the batch (it is retried next pass); a record that does
    /// not decode is logged and skipped so one bad document cannot pin the
    /// cursor forever.
    func fetchRecords(_ entries: [DeltaEntry]) async throws -> [CVERecord] {
        var out: [CVERecord?] = Array(repeating: nil, count: entries.count)
        var next = 0
        try await withThrowingTaskGroup(of: (Int, CVERecord?).self) { group in
            func enqueue() {
                guard next < entries.count else { return }
                let index = next
                let entry = entries[index]
                next += 1
                group.addTask {
                    do {
                        return (index, try await self.fetchRecord(url: entry.githubLink))
                    } catch let error as CVERecord.DecodeError {
                        Log.info("cve-feed: skipping \(entry.cveId): \(error.localizedDescription)")
                        return (index, nil)
                    }
                }
            }
            for _ in 0..<min(Self.recordConcurrency, entries.count) { enqueue() }
            while let (index, record) = try await group.next() {
                out[index] = record
                enqueue()
            }
        }
        return out.compactMap { $0 }
    }

    // MARK: deltaLog

    struct DeltaEntry: Sendable {
        var cveId: String
        var githubLink: URL
    }

    struct DeltaBatch: Sendable {
        var fetchTime: Date
        var fetchTimeText: String
        /// `new` then `updated`, one entry per CVE (the later wins).
        var entries: [DeltaEntry]
    }

    private struct RawBatch: Decodable {
        struct Entry: Decodable {
            var cveId: String
            var githubLink: String?
        }
        var fetchTime: String
        var new: [Entry]?
        var updated: [Entry]?
    }

    static func parseDeltaLog(_ data: Data) throws -> [DeltaBatch] {
        let raw: [RawBatch]
        do {
            raw = try JSONDecoder().decode([RawBatch].self, from: data)
        } catch {
            throw FeedError.badDeltaLog(String(describing: error))
        }
        return raw.compactMap { batch in
            guard let time = CVEDate.parse(batch.fetchTime) else { return nil }
            var seen = Set<String>()
            var entries: [DeltaEntry] = []
            for entry in ((batch.new ?? []) + (batch.updated ?? [])).reversed() {
                guard seen.insert(entry.cveId).inserted, let link = entry.githubLink.flatMap(URL.init(string:)) else { continue }
                entries.append(DeltaEntry(cveId: entry.cveId, githubLink: link))
            }
            return DeltaBatch(fetchTime: time, fetchTimeText: batch.fetchTime, entries: entries.reversed())
        }
    }
}
