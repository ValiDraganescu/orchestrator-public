import Foundation
import OrchestratorCore

// EPSS from FIRST's API (spec §6): the probability (0–1) that a CVE is
// exploited in the next 30 days, with its percentile. `GET
// https://api.first.org/data/v1/epss?cve=a,b,…`, at most 100 ids per call,
// no auth. Scores are written to `records.epss` / `epss_percentile`.

public struct EPSSClient: Sendable {
    public static let endpoint = URL(string: "https://api.first.org/data/v1/epss")!
    public static let batchSize = 100

    public struct Score: Sendable, Equatable {
        public var epss: Double
        public var percentile: Double
        public var date: String?
    }

    public enum ClientError: Error, LocalizedError {
        case http(Int)
        case badResponse(String)
        public var errorDescription: String? {
            switch self {
            case .http(let code): return "EPSS: HTTP \(code)"
            case .badResponse(let why): return "EPSS: \(why)"
            }
        }
    }

    let fetcher: HTTPFetching
    let endpoint: URL

    public init(fetcher: HTTPFetching = URLSessionFetcher(), endpoint: URL = EPSSClient.endpoint) {
        self.fetcher = fetcher
        self.endpoint = endpoint
    }

    /// Scores for the given ids, in batches of 100. Ids FIRST does not know
    /// are simply absent from the result.
    public func scores(for cveIDs: [String]) async throws -> [String: Score] {
        var out: [String: Score] = [:]
        var unique: [String] = []
        var seen = Set<String>()
        for id in cveIDs where seen.insert(id).inserted { unique.append(id) }
        var index = 0
        while index < unique.count {
            let batch = Array(unique[index..<min(index + Self.batchSize, unique.count)])
            index += Self.batchSize
            var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "cve", value: batch.joined(separator: ","))]
            let (data, response) = try await fetcher.fetch(URLRequest(url: components.url!))
            guard (200..<300).contains(response.statusCode) else { throw ClientError.http(response.statusCode) }
            for (id, score) in try Self.parse(data) { out[id] = score }
        }
        return out
    }

    /// Fetches and stores the scores; returns how many records were updated.
    @discardableResult
    public func refresh(cveIDs: [String], into database: SecurityDatabase) async throws -> Int {
        let scores = try await self.scores(for: cveIDs)
        var written = 0
        try database.transaction {
            for (id, score) in scores {
                try database.setEPSS(cveID: id, epss: score.epss, percentile: score.percentile)
                written += 1
            }
            var state = database.feedState(.epss) ?? FeedState(source: .epss)
            state.lastOKAt = Date()
            state.lastError = nil
            try database.putFeedState(state)
        }
        return written
    }

    private struct Envelope: Decodable {
        struct Row: Decodable {
            var cve: String
            var epss: String
            var percentile: String
            var date: String?
        }
        var status: String?
        var data: [Row]?
    }

    static func parse(_ data: Data) throws -> [String: Score] {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw ClientError.badResponse(String(describing: error))
        }
        guard envelope.status == nil || envelope.status == "OK" else { throw ClientError.badResponse("status \(envelope.status ?? "")") }
        var out: [String: Score] = [:]
        for row in envelope.data ?? [] {
            guard let epss = Double(row.epss), let percentile = Double(row.percentile) else { continue }
            out[row.cve] = Score(epss: epss, percentile: percentile, date: row.date)
        }
        return out
    }
}
