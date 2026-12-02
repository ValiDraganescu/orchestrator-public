import Foundation

// One CVE JSON 5 document (`cveMetadata` + `containers.cna` / `containers.adp[]`)
// decoded into the columns the store keeps (`CVESummary`) and the package
// rows the matcher reads (`AffectedPackage`, one per `affected[]` entry).
// The raw document is kept beside them: the UI shows the record, and a
// future column is derived from it without a refetch.
//
// Decoding is lenient on purpose. CNAs fill the schema unevenly (spec §2):
// a missing or odd field never fails the record; it only leaves that column
// empty. What must be present is `cveMetadata.cveId` and `containers.cna`.

public struct CVERecord: Sendable {
    public var summary: CVESummary
    public var affected: [AffectedPackage]
    /// The document as fetched.
    public var raw: Data

    /// A machine-readable fixed version, an unaffected boundary, or a
    /// `solutions` text (spec §2 "fix signal"; `records.has_fix_signal`).
    public var hasFixSignal: Bool {
        summary.solutions != nil || affected.contains { !$0.fixedVersions.isEmpty }
    }

    public enum DecodeError: Error, LocalizedError {
        case notARecord(String)
        public var errorDescription: String? {
            if case .notARecord(let why) = self { return "not a CVE record: \(why)" }
            return nil
        }
    }

    public init(summary: CVESummary, affected: [AffectedPackage], raw: Data) {
        self.summary = summary
        self.affected = affected
        self.raw = raw
    }

    public static func decode(_ data: Data) throws -> CVERecord {
        let doc: Document
        do {
            doc = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw DecodeError.notARecord(String(describing: error))
        }
        guard doc.cveMetadata.cveId.hasPrefix("CVE-") else { throw DecodeError.notARecord("cveId \(doc.cveMetadata.cveId)") }
        let meta = doc.cveMetadata
        let cna = doc.containers.cna
        let cisa = doc.containers.adp?.first { $0.providerMetadata?.shortName == "CISA-ADP" }

        // CNA CVSS first, the CISA ADP's as the fallback (spec §5 `severity`).
        let cvss = bestCVSS(cna.metrics) ?? bestCVSS(cisa?.metrics)
        let ssvc = cisa?.metrics?.lazy.compactMap(\.ssvc).first

        let fallbackSummary = englishText(cna.descriptions) ?? englishText(cna.rejectedReasons) ?? ""
        let summary = CVESummary(
            id: meta.cveId,
            state: meta.state ?? "PUBLISHED",
            assigner: meta.assignerShortName,
            publishedAt: meta.datePublished.flatMap(CVEDate.parse),
            updatedAt: (meta.dateUpdated ?? cna.providerMetadata?.dateUpdated).flatMap(CVEDate.parse),
            title: cna.title ?? "",
            summary: fallbackSummary,
            cvssScore: cvss?.score,
            cvssVector: cvss?.vector,
            severity: cvss.map { Severity(cvss: $0.score) },
            ssvcExploitation: ssvc?.exploitation,
            ssvcAutomatable: ssvc?.automatable,
            solutions: englishText(cna.solutions),
            workarounds: englishText(cna.workarounds),
            references: (cna.references ?? []).compactMap(\.url).filter { !$0.isEmpty }
        )

        var affected = (cna.affected ?? []).compactMap { affectedPackage($0, source: .cna) }
        // ADP containers rarely add `affected`; when one does it is a second
        // opinion, kept as `.adp` so the matcher can prefer the CNA's.
        for adp in doc.containers.adp ?? [] {
            affected += (adp.affected ?? []).compactMap { affectedPackage($0, source: .adp) }
        }
        return CVERecord(summary: summary, affected: affected, raw: data)
    }

    // MARK: Affected

    static func affectedPackage(_ a: Affected, source: AffectedPackage.Source) -> AffectedPackage? {
        let package = a.packageName?.trimmingCharacters(in: .whitespaces)
        var versions: [String] = []
        var ranges: [VersionRangeSpec] = []
        var fixed: [String] = []
        var unaffectedStarts: [String] = []

        for v in a.versions ?? [] {
            let status = (v.status ?? "affected").lowercased()
            let kind: VersionRangeSpec.Kind = v.versionType?.lowercased() == "git" ? .git : .ecosystem
            if status == "unaffected" {
                // `{version: X, lessThanOrEqual: X.*, status: unaffected}` is the
                // kernel's "fixed in X" (and a Red Hat "not shipped" line); the
                // boundary is a fixed version unless it is the start of time.
                if let start = v.version, kind == .ecosystem, start != "0", !start.contains("*") {
                    fixed += unaffectedBoundaries(start)
                }
                unaffectedStarts.append(v.version ?? "0")
                continue
            }
            guard status == "affected" else { continue }
            if let lessThan = v.lessThan {
                ranges.append(VersionRangeSpec(kind: kind, events: [.introduced(normalizedStart(v.version)), .fixed(lessThan)]))
                if kind == .ecosystem { fixed.append(lessThan) }
            } else if let lte = v.lessThanOrEqual {
                ranges.append(VersionRangeSpec(kind: kind, events: [.introduced(normalizedStart(v.version)), .lastAffected(lte)]))
            } else if let text = v.version {
                let parsed = parseVersionExpression(text)
                ranges += parsed.ranges
                fixed += parsed.ranges.flatMap { $0.events.compactMap { if case .fixed(let f) = $0 { return f } else { return nil } } }
                versions += parsed.versions
            }
        }

        // `defaultStatus: affected` with only unaffected lines (Red Hat's
        // "fixed from X" shape): everything below the lowest boundary.
        if ranges.isEmpty, versions.isEmpty, a.defaultStatus?.lowercased() == "affected",
           let lowest = fixed.min(by: naiveVersionLess) {
            ranges.append(VersionRangeSpec(events: [.introduced("0"), .fixed(lowest)]))
        }

        let purl = a.packageURL
        let ecosystem = ecosystemFor(purl: purl, collectionURL: a.collectionURL)
        let name = package ?? purlName(purl)
        guard name != nil || a.product != nil || a.vendor != nil || purl != nil else { return nil }

        var seen = Set<String>()
        let fixedVersions = fixed.filter { seen.insert($0).inserted }.sorted(by: naiveVersionLess)
        return AffectedPackage(
            ecosystem: ecosystem,
            package: name,
            purl: purl,
            vendor: a.vendor,
            product: a.product,
            versions: versions,
            ranges: ranges,
            fixedVersions: fixedVersions,
            source: source
        )
    }

    /// `8.1.*` → `8.1.0`, nil → `0` (the OSV "from the beginning").
    static func normalizedStart(_ version: String?) -> String {
        guard let version, !version.isEmpty else { return "0" }
        if version.hasSuffix(".*") { return String(version.dropLast(2)) + ".0" }
        return version
    }

    /// GitHub's and OpenJS's CNAs write the range into `version` as text:
    /// `< 6.21.3`, `>= 1.0.0, < 1.2.3`, `<= 2.0`, `>= 3.0`, `= 1.4`, and one
    /// line per release line in a single string, `>= 6.0.0 < 6.24.0; 7.0.0
    /// < 7.24.0` (`;` or `||` between lines; a bare version before a bound
    /// is where that line starts). Anything without an operator is one
    /// affected version. A clause that isn't a version is dropped, never
    /// kept as a bound: an unbounded range would match every later release.
    static func parseVersionExpression(_ text: String) -> (ranges: [VersionRangeSpec], versions: [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("<") || trimmed.contains(">") || trimmed.hasPrefix("=") else {
            return ([], trimmed.isEmpty ? [] : [trimmed])
        }
        var ranges: [VersionRangeSpec] = []
        var versions: [String] = []
        let lines = trimmed.replacingOccurrences(of: "||", with: ";").split(separator: ";")
        for line in lines {
            var introduced: String?
            var upper: VersionRangeSpec.Event?
            var exact: String?
            for (op, value) in versionClauses(String(line)) {
                switch op {
                case ">=", ">": introduced = value      // no "introduced after" in OSV; the next version is unknown
                case "<": upper = .fixed(value)
                case "<=": upper = .lastAffected(value)
                case "=", "==": exact = value
                case "": if introduced == nil && upper == nil { introduced = value }
                default: continue
                }
            }
            if let upper {
                ranges.append(VersionRangeSpec(events: [.introduced(introduced ?? "0"), upper]))
            } else if let exact {
                versions.append(exact)
            } else if let introduced, line.contains(">") {
                ranges.append(VersionRangeSpec(events: [.introduced(introduced)]))
            }
        }
        return (ranges, versions)
    }

    /// `>= 6.0.0 < 6.24.0` → [(">=", "6.0.0"), ("<", "6.24.0")]; a version
    /// with no operator comes back with "". Values must start with a digit
    /// (or `v`): prose and stray punctuation never become a bound.
    static func versionClauses(_ line: String) -> [(String, String)] {
        let pattern = #"(<=|>=|==|<|>|=)?\s*(v?[0-9][0-9A-Za-z.+~_:-]*)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = line as NSString
        return re.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { m in
            let op = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
            var value = ns.substring(with: m.range(at: 2))
            while value.hasSuffix(":") || value.hasSuffix("-") || value.hasSuffix(".") { value.removeLast() }
            return (op, value)
        }
    }

    /// An `unaffected` line's boundary: one version, or several written into
    /// one string (`6.24.0: 7.24.0`, `6.24.0, 7.24.0`).
    static func unaffectedBoundaries(_ text: String) -> [String] {
        guard text.contains(where: { $0 == " " || $0 == ";" || $0 == "," }) else { return [text] }
        return versionClauses(text).map(\.1)
    }

    private static func splitOperator(_ clause: String) -> (String, String)? {
        for op in ["<=", ">=", "==", "<", ">", "="] where clause.hasPrefix(op) {
            return (op, clause.dropFirst(op.count).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// Dotted-numeric compare for sorting fixed versions; the real
    /// per-ecosystem order is `VersionRange`'s job.
    static func naiveVersionLess(_ a: String, _ b: String) -> Bool {
        let pa = a.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0) ?? 0 }
        let pb = b.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0) ?? 0 }
        for (x, y) in zip(pa, pb) where x != y { return x < y }
        return pa.count == pb.count ? a < b : pa.count < pb.count
    }

    // MARK: Ecosystem hints

    static func ecosystemFor(purl: String?, collectionURL: String?) -> Ecosystem? {
        if let purl, purl.hasPrefix("pkg:") {
            let type = purl.dropFirst(4).split(separator: "/", maxSplits: 1).first.map { String($0).lowercased() } ?? ""
            switch type {
            case "npm": return .npm
            case "pypi": return .pypi
            case "cargo": return .crates
            case "golang": return .go
            case "gem": return .rubyGems
            case "composer": return .packagist
            case "swift": return .swiftURL
            case "": break
            default: return Ecosystem(type)
            }
        }
        guard let host = collectionURL.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return nil }
        switch host {
        case "registry.npmjs.org", "www.npmjs.com", "npmjs.com": return .npm
        case "pypi.org", "pypi.python.org": return .pypi
        case "crates.io": return .crates
        case "pkg.go.dev", "proxy.golang.org": return .go
        case "rubygems.org": return .rubyGems
        case "packagist.org": return .packagist
        default: return nil
        }
    }

    /// `pkg:npm/%40scope/name@1.0` → `@scope/name`.
    static func purlName(_ purl: String?) -> String? {
        guard let purl, purl.hasPrefix("pkg:") else { return nil }
        var rest = String(purl.dropFirst(4))
        if let q = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) { rest = String(rest[..<q]) }
        if let at = rest.lastIndex(of: "@"), rest.distance(from: rest.startIndex, to: at) > 0 { rest = String(rest[..<at]) }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: true).dropFirst()
        guard !parts.isEmpty else { return nil }
        return parts.map { $0.removingPercentEncoding ?? String($0) }.joined(separator: "/")
    }

    // MARK: Metrics

    struct CVSS { var score: Double; var vector: String? }

    /// The highest CVSS version present (v4 > v3.1 > v3.0 > v2).
    static func bestCVSS(_ metrics: [Metric]?) -> CVSS? {
        guard let metrics else { return nil }
        for key in [\Metric.cvssV4_0, \Metric.cvssV3_1, \Metric.cvssV3_0, \Metric.cvssV2_0] {
            if let m = metrics.lazy.compactMap({ $0[keyPath: key] }).first, let score = m.baseScore {
                return CVSS(score: score, vector: m.vectorString)
            }
        }
        return nil
    }

    static func englishText(_ entries: [LangText]?) -> String? {
        guard let entries, !entries.isEmpty else { return nil }
        let english = entries.filter { ($0.lang ?? "en").lowercased().hasPrefix("en") }
        let picked = english.isEmpty ? [entries[0]] : english
        let texts = picked.compactMap { $0.value?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    // MARK: Document shape (the parts we read)

    struct Document: Decodable {
        var cveMetadata: Metadata
        var containers: Containers
    }

    struct Metadata: Decodable {
        var cveId: String
        var state: String?
        var assignerShortName: String?
        var datePublished: String?
        var dateUpdated: String?
    }

    struct Containers: Decodable {
        var cna: Container
        var adp: [Container]?
    }

    struct Container: Decodable {
        var providerMetadata: ProviderMetadata?
        var title: String?
        var descriptions: [LangText]?
        var rejectedReasons: [LangText]?
        var solutions: [LangText]?
        var workarounds: [LangText]?
        var affected: [Affected]?
        var metrics: [Metric]?
        var references: [Reference]?
    }

    struct ProviderMetadata: Decodable {
        var shortName: String?
        var dateUpdated: String?
    }

    struct LangText: Decodable {
        var lang: String?
        var value: String?
    }

    struct Reference: Decodable {
        var url: String?
    }

    struct Affected: Decodable {
        var vendor: String?
        var product: String?
        var packageName: String?
        var packageURL: String?
        var collectionURL: String?
        var defaultStatus: String?
        var versions: [Version]?
    }

    struct Version: Decodable {
        var version: String?
        var status: String?
        var versionType: String?
        var lessThan: String?
        var lessThanOrEqual: String?
    }

    /// One `metrics[]` entry. Every key is optional and decoded on its own,
    /// so an `other` block of any shape leaves the CVSS keys readable.
    struct Metric: Decodable {
        var cvssV4_0: CVSSBlock?
        var cvssV3_1: CVSSBlock?
        var cvssV3_0: CVSSBlock?
        var cvssV2_0: CVSSBlock?
        var ssvc: SSVC?

        private enum Keys: String, CodingKey { case cvssV4_0, cvssV3_1, cvssV3_0, cvssV2_0, other }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            cvssV4_0 = try? c.decodeIfPresent(CVSSBlock.self, forKey: .cvssV4_0)
            cvssV3_1 = try? c.decodeIfPresent(CVSSBlock.self, forKey: .cvssV3_1)
            cvssV3_0 = try? c.decodeIfPresent(CVSSBlock.self, forKey: .cvssV3_0)
            cvssV2_0 = try? c.decodeIfPresent(CVSSBlock.self, forKey: .cvssV2_0)
            if let other = try? c.decodeIfPresent(Other.self, forKey: .other), other.type?.lowercased() == "ssvc" {
                ssvc = other.content.flatMap(SSVC.init)
            }
        }
    }

    struct CVSSBlock: Decodable {
        var baseScore: Double?
        var vectorString: String?
    }

    struct Other: Decodable {
        var type: String?
        var content: SSVCContent?
    }

    /// `{"options": [{"Exploitation": "active"}, {"Automatable": "yes"}, …]}`.
    struct SSVCContent: Decodable {
        var options: [[String: String]]?
    }

    struct SSVC {
        var exploitation: String?
        var automatable: String?

        init?(_ content: SSVCContent) {
            for option in content.options ?? [] {
                for (key, value) in option {
                    switch key.lowercased() {
                    case "exploitation": exploitation = value.lowercased()
                    case "automatable": automatable = value.lowercased()
                    default: break
                    }
                }
            }
            if exploitation == nil && automatable == nil { return nil }
        }
    }
}

/// CVE List timestamps: ISO 8601, with or without fractional seconds, with
/// or without a zone (`2026-10-21T21:15:17.882Z`, `2024-03-29T16:51:12`).
public enum CVEDate {
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let whole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let lock = NSLock()

    public static func parse(_ text: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        var s = text.trimmingCharacters(in: .whitespaces)
        let hasZone = s.hasSuffix("Z") || s.range(of: #"[+-]\d\d:\d\d$"#, options: .regularExpression) != nil
        if !hasZone { s += "Z" }
        return fractional.date(from: s) ?? whole.date(from: s)
    }

    /// The deltaLog's own spelling, so cursors compare as strings too.
    public static func format(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return fractional.string(from: date)
    }
}
