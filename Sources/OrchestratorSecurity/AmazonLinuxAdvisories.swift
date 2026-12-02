import Foundation

// Amazon Linux's security advisories (ALAS). OSV has no Amazon Linux
// ecosystem, but every Amazon Linux repository ships its advisories as
// `repodata/updateinfo.xml.gz` (what `dnf updateinfo` reads): each update
// names its CVEs and the fixed `name-epoch:version-release` of every
// package. Fetched through `HTTPFetching` like OSV, turned into
// `OSVVulnerability`s so the matcher treats them like any distro advisory.

public struct AmazonLinuxAdvisories: Sendable {
    /// The `mirror.list` of each release's core repository: one line, the
    /// repository's current base URL.
    public static let mirrorLists: [String: URL] = [
        "2023": URL(string: "https://cdn.amazonlinux.com/al2023/core/mirrors/latest/x86_64/mirror.list")!,
        "2": URL(string: "https://cdn.amazonlinux.com/2/core/latest/x86_64/mirror.list")!,
    ]

    let fetcher: HTTPFetching

    public init(fetcher: HTTPFetching = URLSessionFetcher()) {
        self.fetcher = fetcher
    }

    /// Every advisory of one release (`2023`, `2`): mirror.list →
    /// `repodata/repomd.xml` → the updateinfo it names → gunzip → parse.
    public func advisories(release: String) async throws -> [OSVVulnerability] {
        guard let list = Self.mirrorLists[release] else { throw OSVError.malformed("no Amazon Linux \(release) repository known") }
        let mirrors = String(decoding: try await get(list), as: UTF8.self)
        guard let line = mirrors.split(whereSeparator: \.isNewline).first.map({ $0.trimmingCharacters(in: .whitespaces) }),
              var base = URL(string: line) else {
            throw OSVError.malformed("Amazon Linux \(release) mirror.list is empty")
        }
        if !base.absoluteString.hasSuffix("/") { base = URL(string: base.absoluteString + "/")! }
        let repomd = try await get(base.appendingPathComponent("repodata/repomd.xml"))
        guard let href = Self.updateInfoLocation(repomd) else { throw OSVError.malformed("Amazon Linux \(release) repomd.xml names no updateinfo") }
        let compressed = try await get(base.appendingPathComponent(href))
        let xml = href.hasSuffix(".gz") ? Gzip.decompress(compressed) : compressed
        guard let xml else { throw OSVError.malformed("Amazon Linux \(release) updateinfo does not gunzip") }
        return Self.parseUpdateInfo(xml, release: release)
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, response) = try await fetcher.fetch(URLRequest(url: url))
        guard (200..<300).contains(response.statusCode) else { throw OSVError.http(response.statusCode) }
        return data
    }

    // MARK: Parsing

    /// `<data type="updateinfo"><location href="repodata/…updateinfo.xml.gz"/>`.
    public static func updateInfoLocation(_ repomd: Data) -> String? {
        let delegate = RepomdDelegate()
        let parser = XMLParser(data: repomd)
        parser.delegate = delegate
        parser.parse()
        return delegate.href
    }

    /// One `OSVVulnerability` per (advisory, CVE): findings and KEV are per
    /// CVE, and an ALAS bundles several. The id is `ALAS2023-2024-512/CVE-…`
    /// (the bare ALAS id when it names no CVE), the CVE its alias, the
    /// ALAS id too. Each package appears once (the arches share a
    /// version), fixed at its `epoch:version-release`.
    public static func parseUpdateInfo(_ xml: Data, release: String) -> [OSVVulnerability] {
        let delegate = UpdateInfoDelegate()
        let parser = XMLParser(data: xml)
        parser.delegate = delegate
        parser.parse()
        let ecosystem = Ecosystem("Amazon Linux:\(release)")
        var out: [OSVVulnerability] = []
        for u in delegate.updates where !u.packages.isEmpty {
            var seen = Set<String>()
            let affected = u.packages.compactMap { p -> AffectedPackage? in
                guard seen.insert(p.name).inserted else { return nil }
                return AffectedPackage(ecosystem: ecosystem, package: p.name,
                                       ranges: [VersionRangeSpec(kind: .ecosystem, events: [.introduced("0"), .fixed(p.evr)])],
                                       fixedVersions: [p.evr], source: .vendor)
            }
            let page = "https://alas.aws.amazon.com/\(release == "2023" ? "AL2023" : "AL2")/\(u.id).html"
            let base = OSVVulnerability(id: u.id, aliases: [], summary: u.title, details: u.description,
                                        modified: u.updated ?? u.issued, published: u.issued, cvssVector: nil, cvssScore: nil,
                                        severity: severity(u.severity), affected: affected, references: [page], withdrawn: nil)
            if u.cves.isEmpty {
                out.append(base)
                continue
            }
            for cve in u.cves {
                var v = base
                v.id = "\(u.id)/\(cve)"
                v.aliases = [cve, u.id]
                out.append(v)
            }
        }
        return out
    }

    /// ALAS ratings: Critical / Important / Medium / Low.
    static func severity(_ label: String?) -> Severity? {
        switch label?.lowercased() {
        case "critical": return .critical
        case "important": return .high
        case "medium", "moderate": return .medium
        case "low": return .low
        default: return nil
        }
    }

    /// `2023-02-17 20:41:00` (UTC).
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }

    struct Update {
        var id = ""
        var title = ""
        var description = ""
        var severity: String?
        var issued: Date?
        var updated: Date?
        var cves: [String] = []
        var packages: [RPMPackage] = []
    }

    private final class RepomdDelegate: NSObject, XMLParserDelegate {
        var href: String?
        private var inUpdateInfo = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            if name == "data" { inUpdateInfo = attributes["type"] == "updateinfo" }
            if name == "location", inUpdateInfo, href == nil { href = attributes["href"] }
        }
    }

    private final class UpdateInfoDelegate: NSObject, XMLParserDelegate {
        var updates: [Update] = []
        private var current: Update?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "update": current = Update()
            case "issued": current?.issued = AmazonLinuxAdvisories.date(attributes["date"])
            case "updated": current?.updated = AmazonLinuxAdvisories.date(attributes["date"])
            case "reference":
                if attributes["type"] == "cve", let id = attributes["id"], current?.cves.contains(id) == false { current?.cves.append(id) }
            case "package":
                guard let n = attributes["name"], let v = attributes["version"], let r = attributes["release"] else { return }
                current?.packages.append(RPMPackage(name: n, epoch: attributes["epoch"].flatMap { Int($0) }, version: v, release: r,
                                                    arch: attributes["arch"]))
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "id": current?.id = value
            case "title": current?.title = value
            case "description": current?.description = value
            case "severity": current?.severity = value
            case "update":
                if let u = current, !u.id.isEmpty { updates.append(u) }
                current = nil
            default: break
            }
            text = ""
        }
    }
}
