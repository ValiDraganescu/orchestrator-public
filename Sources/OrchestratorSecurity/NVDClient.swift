import Foundation
import OrchestratorCore

// NVD API 2.0, on demand only (spec §6): for a CVE tied to an open finding
// that nobody scored, `?cveId=` at most once per 12 h per CVE
// (`records.nvd_checked_at`). The Keychain key, when set, goes in the
// `apiKey` header (50 requests / 30 s instead of 5). The design never waits
// on NVD: a miss just leaves the severity empty.

public struct NVDClient: Sendable {
    public static let endpoint = URL(string: "https://services.nvd.nist.gov/rest/json/cves/2.0")!
    public static let recheckInterval: TimeInterval = 12 * 3600

    /// Seconds between requests: NVD allows 5 per rolling 30 s without a key
    /// and 50 with one; this stays under both.
    public static func pace(hasKey: Bool) -> TimeInterval { hasKey ? 0.7 : 6.5 }
    /// Requests one engine pass may make; the 12 h per-CVE recheck carries
    /// the rest to later passes (about 4 min of pacing without a key).
    public static func lookupsPerPass(hasKey: Bool) -> Int { hasKey ? 300 : 40 }

    public struct Result: Sendable, Equatable {
        public var cveID: String
        public var score: Double?
        public var vector: String?
        public var version: String?
        /// NVD's `vulnStatus` (`Analyzed`, `Awaiting Analysis`, …).
        public var status: String?
    }

    public enum ClientError: Error, LocalizedError {
        case http(Int)
        case badResponse(String)
        public var errorDescription: String? {
            switch self {
            case .http(let code): return "NVD: HTTP \(code)"
            case .badResponse(let why): return "NVD: \(why)"
            }
        }
    }

    let fetcher: HTTPFetching
    let endpoint: URL
    let apiKey: String?
    let now: @Sendable () -> Date

    public init(fetcher: HTTPFetching = URLSessionFetcher(), apiKey: String? = nil, endpoint: URL = NVDClient.endpoint,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.fetcher = fetcher
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.now = now
    }

    /// One lookup, no throttling.
    public func lookup(cveID: String) async throws -> Result? {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "cveId", value: cveID)]
        var request = URLRequest(url: components.url!)
        if let apiKey, !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "apiKey") }
        let (data, response) = try await fetcher.fetch(request)
        guard (200..<300).contains(response.statusCode) else { throw ClientError.http(response.statusCode) }
        return try Self.parse(data).first { $0.cveID == cveID } ?? Self.parse(data).first
    }

    /// Looks the CVE up unless it was checked within 12 h, marks it checked,
    /// and stores NVD's CVSS when the record has none. Returns nil when the
    /// throttle skipped the call.
    public func enrich(cveID: String, into database: SecurityDatabase, force: Bool = false) async throws -> Result? {
        if !force, let checked = database.nvdCheckedAt(cveID: cveID), now().timeIntervalSince(checked) < Self.recheckInterval {
            return nil
        }
        let result: Result?
        do {
            result = try await lookup(cveID: cveID)
        } catch {
            try? database.markNVDChecked(cveID: cveID, at: now())
            throw error
        }
        try database.transaction {
            try database.markNVDChecked(cveID: cveID, at: now())
            if let result, let score = result.score {
                try database.setCVSS(cveID: cveID, score: score, vector: result.vector, onlyIfMissing: true)
            }
            var state = database.feedState(.nvd) ?? FeedState(source: .nvd)
            state.lastOKAt = now()
            state.lastError = nil
            try database.putFeedState(state)
        }
        return result ?? Result(cveID: cveID)
    }

    // MARK: Response

    private struct Envelope: Decodable {
        struct Item: Decodable { var cve: CVE }
        struct CVE: Decodable {
            var id: String
            var vulnStatus: String?
            var metrics: Metrics?
        }
        struct Metrics: Decodable {
            var cvssMetricV40: [Metric]?
            var cvssMetricV31: [Metric]?
            var cvssMetricV30: [Metric]?
            var cvssMetricV2: [Metric]?
        }
        struct Metric: Decodable {
            var type: String?
            var cvssData: CVSSData?
        }
        struct CVSSData: Decodable {
            var version: String?
            var vectorString: String?
            var baseScore: Double?
        }
        var vulnerabilities: [Item]?
    }

    /// Highest CVSS version present; within a version NVD's own
    /// (`Primary`) entry over a CNA's (`Secondary`).
    static func parse(_ data: Data) throws -> [Result] {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw ClientError.badResponse(String(describing: error))
        }
        return (envelope.vulnerabilities ?? []).map { item in
            let cve = item.cve
            var result = Result(cveID: cve.id, status: cve.vulnStatus)
            let lists = [cve.metrics?.cvssMetricV40, cve.metrics?.cvssMetricV31, cve.metrics?.cvssMetricV30, cve.metrics?.cvssMetricV2]
            for list in lists {
                guard let list, !list.isEmpty else { continue }
                let pick = list.first { $0.type?.lowercased() == "primary" && $0.cvssData?.baseScore != nil }
                    ?? list.first { $0.cvssData?.baseScore != nil }
                guard let data = pick?.cvssData, let score = data.baseScore else { continue }
                result.score = score
                result.vector = data.vectorString
                result.version = data.version
                break
            }
            return result
        }
    }
}
