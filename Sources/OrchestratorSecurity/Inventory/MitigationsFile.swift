import Foundation

/// A vulnerability the project mitigated in code rather than by upgrading
/// (spec §11): the record lives IN the checkout, at
/// `.orchestrator/security-mitigations.json`, so it travels with the
/// branch, merges with the mitigation, and every checkout that has the
/// code also has the mark. A finding whose `(vuln, ecosystem, package,
/// installed)` matches an entry reads `mitigated`; it still closes only
/// when a rescan no longer finds the version, and it reopens when the
/// entry goes or the installed version moves (the mitigation was judged
/// for that version).
public struct Mitigation: Hashable, Codable, Sendable {
    /// The CVE or advisory id the finding carries (`vulnID` or `cveID`).
    public var vulnID: String
    public var ecosystem: String
    public var package: String
    /// The installed version the mitigation was written for.
    public var version: String
    /// What was done and where (the operator reads it in the finding row).
    public var note: String
    public var mitigatedAt: Date

    public init(vulnID: String, ecosystem: String, package: String, version: String, note: String, mitigatedAt: Date = Date()) {
        self.vulnID = vulnID
        self.ecosystem = ecosystem
        self.package = package
        self.version = version
        self.note = note
        self.mitigatedAt = mitigatedAt
    }

    enum CodingKeys: String, CodingKey {
        case vulnID = "vuln_id", ecosystem, package, version, note, mitigatedAt = "mitigated_at"
    }

    /// The entry for a finding: same id (the advisory's or the CVE's),
    /// ecosystem and package (case-insensitive), same installed version.
    public static func match(_ entries: [Mitigation], finding: Finding) -> Mitigation? {
        let ids = Set([finding.vulnID.lowercased(), finding.cveID?.lowercased() ?? ""])
        return entries.first { m in
            ids.contains(m.vulnID.lowercased()) && m.ecosystem.lowercased() == finding.ecosystem.rawValue.lowercased()
                && m.package.lowercased() == finding.package.lowercased() && m.version == finding.installed
        }
    }
}

public enum MitigationsFile {
    public static let directory = ".orchestrator"
    public static let fileName = "security-mitigations.json"
    /// Relative to the checkout root.
    public static let relativePath = directory + "/" + fileName

    private struct Document: Codable {
        var mitigations: [Mitigation]
    }

    public static func url(checkoutPath: String) -> URL {
        URL(fileURLWithPath: checkoutPath).appendingPathComponent(directory).appendingPathComponent(fileName)
    }

    /// Parses the document text; a malformed file is an error so the scan
    /// can report it instead of silently reopening every finding.
    public static func parse(_ data: Data) throws -> [Mitigation] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Document.self, from: data).mitigations
    }

    public static func encode(_ entries: [Mitigation]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Document(mitigations: entries)) + Data("\n".utf8)
    }

    /// The checkout's entries; `[]` when there is no file. A file that
    /// doesn't parse throws.
    public static func read(checkoutPath: String) throws -> [Mitigation] {
        let url = url(checkoutPath: checkoutPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try parse(try Data(contentsOf: url))
    }

    /// Adds or replaces the entry for the same vuln × ecosystem × package ×
    /// version, creating `.orchestrator/` when needed. Returns the file's
    /// absolute path.
    @discardableResult
    public static func upsert(_ entry: Mitigation, checkoutPath: String) throws -> String {
        var entries = try read(checkoutPath: checkoutPath)
        entries.removeAll { $0.vulnID.lowercased() == entry.vulnID.lowercased() && $0.ecosystem.lowercased() == entry.ecosystem.lowercased()
            && $0.package.lowercased() == entry.package.lowercased() && $0.version == entry.version }
        entries.append(entry)
        entries.sort { ($0.vulnID.lowercased(), $0.package.lowercased(), $0.version) < ($1.vulnID.lowercased(), $1.package.lowercased(), $1.version) }
        let url = url(checkoutPath: checkoutPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode(entries).write(to: url, options: .atomic)
        return url.path
    }
}
