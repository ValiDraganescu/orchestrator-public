import Foundation
import OrchestratorCore

// CISA's Known Exploited Vulnerabilities catalogue (spec §6, hourly). Fetched
// with `If-None-Match`; the catalogue's `cveID`s are diffed against
// `records.kev_added_at`, and each new one sets the KEV columns. A CVE the
// store has not seen yet is fetched from CVE Services first; when that fails
// a stub record from the catalogue's own fields is stored, so the KEV mark
// is never lost.

public actor KEVFeed {
    public static let catalogURL = URL(string: "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json")!
    public static let pollInterval: TimeInterval = 3600

    public struct PassResult: Sendable, Equatable {
        /// CVE ids marked KEV in this pass.
        public var added: [String]
        public var notModified: Bool
        public var catalogVersion: String?
        public var error: String?
    }

    public struct Entry: Decodable, Sendable, Equatable {
        public var cveID: String
        public var vendorProject: String?
        public var product: String?
        public var vulnerabilityName: String?
        public var dateAdded: String
        public var shortDescription: String?
        public var requiredAction: String?
        public var dueDate: String?
        public var knownRansomwareCampaignUse: String?
        public var notes: String?

        public var addedAt: Date? { KEVFeed.day(dateAdded) }
        public var dueAt: Date? { dueDate.flatMap(KEVFeed.day) }
        public var ransomware: Bool { knownRansomwareCampaignUse?.lowercased() == "known" }
    }

    public struct Catalog: Decodable, Sendable {
        public var catalogVersion: String?
        public var dateReleased: String?
        public var vulnerabilities: [Entry]
    }

    let database: SecurityDatabase
    let fetcher: HTTPFetching
    let records: CVEFeed
    let catalogURL: URL
    let now: @Sendable () -> Date

    public init(database: SecurityDatabase, fetcher: HTTPFetching = URLSessionFetcher(), records: CVEFeed,
                catalogURL: URL = KEVFeed.catalogURL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.fetcher = fetcher
        self.records = records
        self.catalogURL = catalogURL
        self.now = now
    }

    public func poll() async -> PassResult {
        var state = database.feedState(.kev) ?? FeedState(source: .kev)
        var result = PassResult(added: [], notModified: false, catalogVersion: state.cursor, error: nil)
        do {
            var request = URLRequest(url: catalogURL)
            if let etag = state.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await fetcher.fetch(request)
            if response.statusCode == 304 {
                result.notModified = true
                state.lastOKAt = now()
                state.lastError = nil
                state.nextDueAt = now().addingTimeInterval(Self.pollInterval)
                try database.putFeedState(state)
                return result
            }
            guard (200..<300).contains(response.statusCode) else { throw CVEFeed.FeedError.http(response.statusCode, catalogURL) }
            let catalog = try JSONDecoder().decode(Catalog.self, from: data)
            result.added = await apply(catalog)
            result.catalogVersion = catalog.catalogVersion
            state.cursor = catalog.catalogVersion
            state.etag = response.value(forHTTPHeaderField: "ETag")
            state.lastOKAt = now()
            state.lastError = nil
            state.nextDueAt = now().addingTimeInterval(Self.pollInterval)
            try database.putFeedState(state)
        } catch {
            result.error = error.localizedDescription
            state.lastError = error.localizedDescription
            state.nextDueAt = now().addingTimeInterval(Self.pollInterval)
            try? database.putFeedState(state)
            Log.info("kev-feed: pass failed: \(error.localizedDescription)")
        }
        return result
    }

    /// Marks every catalogue entry the store does not have as KEV yet.
    /// Returns the ids newly marked.
    public func apply(_ catalog: Catalog) async -> [String] {
        let known = database.kevCVEIDs()
        var added: [String] = []
        for entry in catalog.vulnerabilities where !known.contains(entry.cveID) {
            guard let addedAt = entry.addedAt else { continue }
            if database.summary(id: entry.cveID) == nil {
                await ensureRecord(for: entry)
            }
            do {
                try database.markKEV(cveID: entry.cveID, addedAt: addedAt, dueAt: entry.dueAt, ransomware: entry.ransomware)
                added.append(entry.cveID)
            } catch {
                Log.info("kev-feed: could not mark \(entry.cveID): \(error.localizedDescription)")
            }
        }
        return added
    }

    private func ensureRecord(for entry: Entry) async {
        do {
            let record = try await records.fetchRecord(id: entry.cveID)
            try database.upsert(record, now: now())
        } catch {
            Log.info("kev-feed: \(entry.cveID) not fetched (\(error.localizedDescription)); storing the catalogue's stub")
            let summary = CVESummary(
                id: entry.cveID,
                title: entry.vulnerabilityName ?? "",
                summary: entry.shortDescription ?? "",
                solutions: entry.requiredAction,
                references: entry.notes.map { [$0] } ?? []
            )
            let stub = CVERecord(summary: summary, affected: [AffectedPackage(vendor: entry.vendorProject, product: entry.product, source: .cna)], raw: Data())
            try? database.upsert(stub, now: now())
        }
    }

    /// `2021-11-03` as midnight UTC.
    static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)
    }
}
