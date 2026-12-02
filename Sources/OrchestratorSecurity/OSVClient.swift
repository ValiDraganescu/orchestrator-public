import Foundation

// OSV.dev (https://google.github.io/osv.dev/api/): `querybatch` says which
// vulnerability ids hit a (ecosystem, name, version), `vulns/{id}` is the
// full advisory. Everything goes through `HTTPFetching`, so tests replay
// the JSON fixtures under `Fixtures/matching/` and never touch the network.

/// One `querybatch` query: an inventory row as OSV wants it. `name` is the
/// ecosystem's own package name (a repo URL for `SwiftURL`, the *source*
/// package for Debian, the module path for Go).
public struct OSVQuery: Hashable, Sendable {
    public var ecosystem: Ecosystem
    public var name: String
    public var version: String

    public init(ecosystem: Ecosystem, name: String, version: String) {
        self.ecosystem = ecosystem
        self.name = name
        self.version = version
    }

    public init?(_ item: InventoryItem) {
        guard item.ecosystem.isOSVIndexed else { return nil }
        self.init(ecosystem: item.ecosystem, name: item.name, version: item.version)
    }

    /// The queries one row needs. OSV files Red Hat packages under the
    /// repository they ship from (`Red Hat:enterprise_linux:9::baseos`,
    /// `…::appstream`) and matches that string exactly, and an image's rpm
    /// database doesn't say which; the row is asked under both.
    public static func queries(for item: InventoryItem) -> [OSVQuery] {
        queries(ecosystem: item.ecosystem, name: item.name, version: item.version)
    }

    public static func queries(ecosystem: Ecosystem, name: String, version: String) -> [OSVQuery] {
        guard ecosystem.isOSVIndexed else { return [] }
        if ecosystem.family == "Red Hat", !ecosystem.rawValue.contains("::") {
            return redHatRepositories.map { OSVQuery(ecosystem: Ecosystem("\(ecosystem.rawValue)::\($0)"), name: name, version: version) }
        }
        return [OSVQuery(ecosystem: ecosystem, name: name, version: version)]
    }

    static let redHatRepositories = ["baseos", "appstream"]
}

/// One `querybatch` hit: the advisory id and when it last changed (the
/// cache key for `vulns/{id}`).
public struct OSVHit: Hashable, Sendable {
    public var id: String
    public var modified: Date?
    public init(id: String, modified: Date? = nil) {
        self.id = id
        self.modified = modified
    }
}

/// An OSV advisory, reduced to what the matcher and the UI need.
public struct OSVVulnerability: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    /// `aliases` plus Debian's `upstream` (the CVE a `DEBIAN-CVE-…` tracks).
    public var aliases: [String]
    public var summary: String
    public var details: String
    public var modified: Date?
    public var published: Date?
    public var cvssVector: String?
    public var cvssScore: Double?
    /// From the CVSS v3 score; else the database's own label
    /// (`database_specific.severity`, GitHub's CRITICAL / HIGH / MODERATE /
    /// LOW); nil when nobody scored it.
    public var severity: Severity?
    public var affected: [AffectedPackage]
    public var references: [String]
    public var withdrawn: Date?

    public var cveID: String? {
        if id.hasPrefix("CVE-") { return id }
        return aliases.first { $0.hasPrefix("CVE-") }
    }
    public var isGHSA: Bool { id.hasPrefix("GHSA-") }
}

public enum OSVError: Error, Equatable {
    case http(Int)
    case malformed(String)
}

public struct OSVClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.osv.dev/v1")!
    /// OSV's documented maximum per `querybatch` call.
    public static let batchSize = 1000

    let fetcher: HTTPFetching
    let baseURL: URL

    public init(fetcher: HTTPFetching = URLSessionFetcher(), baseURL: URL = OSVClient.defaultBaseURL) {
        self.fetcher = fetcher
        self.baseURL = baseURL
    }

    /// The hits for every query, in query order (an empty list for a clean
    /// version). Chunks of `batchSize`; a result with `next_page_token` is
    /// re-asked with `page_token` until the page token runs out.
    public func queryBatch(_ queries: [OSVQuery]) async throws -> [[OSVHit]] {
        var results = [[OSVHit]](repeating: [], count: queries.count)
        var chunkStart = 0
        while chunkStart < queries.count {
            let chunk = Array(queries[chunkStart..<min(chunkStart + OSVClient.batchSize, queries.count)])
            // (index into `queries`, page token) still to ask.
            var pending: [(Int, String?)] = chunk.indices.map { (chunkStart + $0, nil) }
            while !pending.isEmpty {
                let body = OSVClient.queryBatchBody(pending.map { (queries[$0.0], $0.1) })
                let data = try await post("querybatch", body: body)
                let pages = try OSVClient.parseQueryBatch(data)
                guard pages.count == pending.count else {
                    throw OSVError.malformed("querybatch returned \(pages.count) results for \(pending.count) queries")
                }
                var next: [(Int, String?)] = []
                for (slot, page) in zip(pending, pages) {
                    results[slot.0] += page.hits
                    if let token = page.nextPageToken, !token.isEmpty { next.append((slot.0, token)) }
                }
                pending = next
            }
            chunkStart += OSVClient.batchSize
        }
        return results
    }

    public func vulnerability(_ id: String) async throws -> OSVVulnerability {
        var request = URLRequest(url: baseURL.appendingPathComponent("vulns/\(id)"))
        request.httpMethod = "GET"
        let (data, response) = try await fetcher.fetch(request)
        guard (200..<300).contains(response.statusCode) else { throw OSVError.http(response.statusCode) }
        return try OSVClient.parseVulnerability(data)
    }

    private func post(_ path: String, body: Data) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await fetcher.fetch(request)
        guard (200..<300).contains(response.statusCode) else { throw OSVError.http(response.statusCode) }
        return data
    }

    // MARK: Wire format

    static func queryBatchBody(_ queries: [(OSVQuery, String?)]) -> Data {
        let list: [[String: Any]] = queries.map { query, token in
            var q: [String: Any] = [
                "package": ["ecosystem": query.ecosystem.rawValue, "name": query.name],
                "version": query.version,
            ]
            if let token { q["page_token"] = token }
            return q
        }
        return (try? JSONSerialization.data(withJSONObject: ["queries": list], options: [.sortedKeys])) ?? Data()
    }

    public struct QueryBatchPage: Equatable, Sendable {
        public var hits: [OSVHit]
        public var nextPageToken: String?
    }

    public static func parseQueryBatch(_ data: Data) throws -> [QueryBatchPage] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else {
            throw OSVError.malformed("querybatch: no results array")
        }
        return results.map { result in
            let vulns = result["vulns"] as? [[String: Any]] ?? []
            return QueryBatchPage(
                hits: vulns.compactMap { v in
                    guard let id = v["id"] as? String else { return nil }
                    return OSVHit(id: id, modified: (v["modified"] as? String).flatMap(OSVDate.parse))
                },
                nextPageToken: result["next_page_token"] as? String)
        }
    }

    public static func parseVulnerability(_ data: Data) throws -> OSVVulnerability {
        guard let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = v["id"] as? String else {
            throw OSVError.malformed("vuln: no id")
        }
        var aliases = v["aliases"] as? [String] ?? []
        for upstream in v["upstream"] as? [String] ?? [] where !aliases.contains(upstream) { aliases.append(upstream) }

        var vector: String?
        var score: Double?
        for entry in v["severity"] as? [[String: Any]] ?? [] {
            guard let type = entry["type"] as? String, let s = entry["score"] as? String else { continue }
            if type == "CVSS_V3" { vector = s; score = CVSS.baseScore(vector: s); break }
            if vector == nil { vector = s }   // CVSS_V4 / CVSS_V2: kept for display, not scored here
        }
        var severity = score.map(Severity.init(cvss:))
        if severity == nil {
            let database = v["database_specific"] as? [String: Any]
            severity = (database?["severity"] as? String).flatMap(severityLabel)
        }
        let source: AffectedPackage.Source = id.hasPrefix("GHSA-") ? .ghsa : .osv
        var affected = (v["affected"] as? [[String: Any]] ?? []).compactMap { parseAffected($0, source: source) }
        if severity == nil {
            for a in v["affected"] as? [[String: Any]] ?? [] {
                if let label = ((a["ecosystem_specific"] as? [String: Any])?["severity"] as? String).flatMap(severityLabel) {
                    severity = label
                    break
                }
            }
        }
        affected = affected.filter { $0.package != nil }

        return OSVVulnerability(
            id: id,
            aliases: aliases,
            summary: v["summary"] as? String ?? "",
            details: v["details"] as? String ?? "",
            modified: (v["modified"] as? String).flatMap(OSVDate.parse),
            published: (v["published"] as? String).flatMap(OSVDate.parse),
            cvssVector: vector,
            cvssScore: score,
            severity: severity,
            affected: affected,
            references: (v["references"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String },
            withdrawn: (v["withdrawn"] as? String).flatMap(OSVDate.parse))
    }

    static func parseAffected(_ a: [String: Any], source: AffectedPackage.Source) -> AffectedPackage? {
        let package = a["package"] as? [String: Any]
        let ranges: [VersionRangeSpec] = (a["ranges"] as? [[String: Any]] ?? []).compactMap { r in
            let kind: VersionRangeSpec.Kind = (r["type"] as? String) == "GIT" ? .git : .ecosystem
            let events: [VersionRangeSpec.Event] = (r["events"] as? [[String: String]] ?? []).compactMap { e in
                if let v = e["introduced"] { return .introduced(v) }
                if let v = e["fixed"] { return .fixed(v) }
                if let v = e["last_affected"] { return .lastAffected(v) }
                if let v = e["limit"] { return .limit(v) }
                return nil
            }
            return events.isEmpty ? nil : VersionRangeSpec(kind: kind, events: events)
        }
        let ecosystem = (package?["ecosystem"] as? String).map { Ecosystem(rawValue: $0) }
        let scheme = ecosystem?.versionScheme ?? .generic
        let fixed = ranges.filter(\.isEvaluable).flatMap(\.fixedVersions)
            .sorted { VersionCompare.isLess($0, $1, scheme: scheme) }
        return AffectedPackage(
            ecosystem: ecosystem,
            package: package?["name"] as? String,
            purl: package?["purl"] as? String,
            versions: a["versions"] as? [String] ?? [],
            ranges: ranges,
            fixedVersions: fixed,
            source: source)
    }

    /// GitHub's and PyPI's labels.
    static func severityLabel(_ label: String) -> Severity? {
        switch label.uppercased() {
        case "CRITICAL": return .critical
        case "HIGH": return .high
        case "MODERATE", "MEDIUM": return .medium
        case "LOW": return .low
        default: return nil
        }
    }
}

/// OSV timestamps are RFC 3339 with up to nine fractional digits
/// (`2026-09-10T03:50:56.329194144Z`), more than `ISO8601DateFormatter`
/// accepts; the fraction is cut to milliseconds first.
public enum OSVDate {
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let lock = NSLock()

    public static func parse(_ s: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = s[s.index(after: dot)..<end]
            let millis = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
            return fractional.date(from: String(s[..<dot]) + "." + millis + String(s[end...]))
        }
        return plain.date(from: s)
    }
}
