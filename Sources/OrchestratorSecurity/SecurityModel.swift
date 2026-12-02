import Foundation

// The shared vocabulary of CVE Watch (`docs/specs/cve-watch.md` §3, `CONTEXT.md`).
// Every part (feeds, inventory, matcher, store, UI, MCP handlers) speaks these
// types, so they stay plain values: Codable, Equatable, Sendable, no behaviour
// beyond small derived properties.

/// A package ecosystem, spelled the way OSV spells it (`npm`, `SwiftURL`, `Go`,
/// `crates.io`, `PyPI`, `RubyGems`, `Packagist`, `Debian:12`, `Alpine:v3.20`,
/// `Ubuntu:24.04:LTS`), plus the non-OSV sources `nix`, `homebrew` and
/// `docker-image`. A string wrapper rather than an enum: distro ecosystems carry
/// a release, and an unknown value from a newer build must still decode.
public struct Ecosystem: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let npm = Ecosystem("npm")
    public static let swiftURL = Ecosystem("SwiftURL")
    public static let go = Ecosystem("Go")
    public static let crates = Ecosystem("crates.io")
    public static let pypi = Ecosystem("PyPI")
    public static let rubyGems = Ecosystem("RubyGems")
    public static let packagist = Ecosystem("Packagist")
    public static let nix = Ecosystem("nix")
    public static let homebrew = Ecosystem("homebrew")
    public static let dockerImage = Ecosystem("docker-image")

    /// The OSV base name: `Debian:12` → `Debian`.
    public var family: String { rawValue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? rawValue }

    /// A Linux distribution's packages (`Debian:12`, `Ubuntu:24.04:LTS`,
    /// `Alpine:v3.20`, `Red Hat:enterprise_linux:9`, `AlmaLinux:9`,
    /// `Rocky Linux:9`, `Amazon Linux:2023`): versioned by the distro,
    /// fixes backported.
    public var isDistro: Bool { Ecosystem.distroFamilies.contains(family) }
    public static let distroFamilies: Set<String> = ["Debian", "Ubuntu", "Alpine", "Red Hat", "AlmaLinux", "Rocky Linux", "Amazon Linux"]

    /// Amazon Linux: OSV has no advisories for it; its own ALAS feed
    /// (`AmazonLinuxAdvisories`) is the source.
    public var isAmazonLinux: Bool { family == "Amazon Linux" }

    /// OSV indexes it, so `querybatch` can match it (Nix, Homebrew and image
    /// references match on the fast path only, spec §8b; Amazon Linux
    /// through ALAS).
    public var isOSVIndexed: Bool { ![Ecosystem.nix, .homebrew, .dockerImage].contains(self) && !isAmazonLinux }

    /// Whether an advisory's `affected` entry for `other` is about this
    /// ecosystem's packages. Releases are exact (`Debian:12` never takes
    /// `Debian:13`'s fix); Red Hat entries carry the repository after `::`
    /// (`Red Hat:enterprise_linux:9::baseos` is `Red Hat:enterprise_linux:9`).
    /// A bare family on either side (`npm`, a CNA's hint) still matches.
    public func covers(_ other: Ecosystem) -> Bool {
        if other == self { return true }
        if other.rawValue.hasPrefix(rawValue + "::") { return true }
        guard other.family == family else { return false }
        return other.rawValue == family || rawValue == family
    }
}

/// What an inventory row belongs to: one checkout of a project, or this Mac.
public enum InventoryScope: Hashable, Codable, Sendable {
    /// `checkoutPath` is the main checkout's or a worktree's root (normalized, no
    /// trailing slash), matching `WorktreeScope`.
    case checkout(projectID: UUID, checkoutPath: String)
    case thisMac

    public var projectID: UUID? {
        if case .checkout(let id, _) = self { return id }
        return nil
    }
    public var checkoutPath: String? {
        if case .checkout(_, let path) = self { return path }
        return nil
    }
}

/// One installed package version found in a lockfile, image or profile.
public struct InventoryItem: Hashable, Codable, Sendable {
    public var scope: InventoryScope
    /// The file it came from, relative to the checkout (`pnpm-lock.yaml`,
    /// `worker/go.mod`, `Dockerfile`), or a source label for This Mac
    /// (`nix profile`, `homebrew`, `docker image postgres:18`).
    public var source: String
    public var ecosystem: Ecosystem
    public var name: String
    public var version: String
    /// Declared in the manifest next to the lockfile (not only transitive).
    public var direct: Bool
    /// How it is pulled in, when the lockfile records it: `next › undici`, or
    /// `Dockerfile › FROM postgres:18` for an image's OS package.
    public var depPath: String?

    public init(scope: InventoryScope, source: String, ecosystem: Ecosystem, name: String, version: String,
                direct: Bool = false, depPath: String? = nil) {
        self.scope = scope
        self.source = source
        self.ecosystem = ecosystem
        self.name = name
        self.version = version
        self.direct = direct
        self.depPath = depPath
    }
}

public enum Severity: Int, Comparable, Codable, Sendable, CaseIterable {
    case none = 0, low, medium, high, critical

    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

    /// CVSS base score bands (v3/v4 share them).
    public init(cvss score: Double) {
        switch score {
        case 9.0...: self = .critical
        case 7.0..<9.0: self = .high
        case 4.0..<7.0: self = .medium
        case 0.1..<4.0: self = .low
        default: self = .none
        }
    }

    public var label: String {
        switch self {
        case .none: return "None"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .critical: return "Critical"
        }
    }
}

/// One OSV-style range event list, for one package. Versions are the
/// ecosystem's own strings; `VersionRange` compares them.
public struct VersionRangeSpec: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// OSV `SEMVER` / `ECOSYSTEM`: ordered versions of the ecosystem.
        case ecosystem
        /// OSV `GIT`: commit hashes, never evaluated against a version.
        case git
    }
    public enum Event: Hashable, Codable, Sendable {
        case introduced(String)   // "0" = from the beginning
        case fixed(String)
        case lastAffected(String)
        case limit(String)
    }
    public var kind: Kind
    public var events: [Event]
    public init(kind: Kind = .ecosystem, events: [Event]) {
        self.kind = kind
        self.events = events
    }
}

/// Where a vulnerability says it applies.
public struct AffectedPackage: Hashable, Codable, Sendable {
    /// `vendor`: a distribution's own advisory feed outside OSV (Amazon
    /// Linux's ALAS).
    public enum Source: String, Codable, Sendable { case cna, adp, osv, ghsa, nvd, vendor }

    public var ecosystem: Ecosystem?
    public var package: String?
    public var purl: String?
    public var vendor: String?
    public var product: String?
    /// Explicitly listed affected versions (CVE `version` entries with
    /// `status: affected` and no range).
    public var versions: [String]
    public var ranges: [VersionRangeSpec]
    /// Every `fixed` version known for this package, lowest first.
    public var fixedVersions: [String]
    public var source: Source

    public init(ecosystem: Ecosystem? = nil, package: String? = nil, purl: String? = nil, vendor: String? = nil,
                product: String? = nil, versions: [String] = [], ranges: [VersionRangeSpec] = [],
                fixedVersions: [String] = [], source: Source) {
        self.ecosystem = ecosystem
        self.package = package
        self.purl = purl
        self.vendor = vendor
        self.product = product
        self.versions = versions
        self.ranges = ranges
        self.fixedVersions = fixedVersions
        self.source = source
    }
}

/// The columns a CVE record contributes to the UI and the matcher, extracted
/// from its CVE JSON 5 document (`CVERecord`).
public struct CVESummary: Hashable, Codable, Sendable, Identifiable {
    public var id: String               // CVE-YYYY-NNNN
    public var state: String            // PUBLISHED | REJECTED
    public var assigner: String?        // CNA short name
    public var publishedAt: Date?
    public var updatedAt: Date?
    public var title: String
    public var summary: String          // first English description
    public var cvssScore: Double?
    public var cvssVector: String?
    public var severity: Severity?      // nil = nobody scored it yet
    public var ssvcExploitation: String?   // none | poc | active
    public var ssvcAutomatable: String?    // yes | no
    public var kevAddedAt: Date?
    public var kevDueAt: Date?
    public var kevRansomware: Bool
    public var epss: Double?
    public var epssPercentile: Double?
    /// `solutions` text, when the CNA wrote one.
    public var solutions: String?
    public var workarounds: String?
    public var references: [String]
    public var seenAt: Date?            // first time this app saw it

    public var isKEV: Bool { kevAddedAt != nil }

    public init(id: String, state: String = "PUBLISHED", assigner: String? = nil, publishedAt: Date? = nil,
                updatedAt: Date? = nil, title: String = "", summary: String = "", cvssScore: Double? = nil,
                cvssVector: String? = nil, severity: Severity? = nil, ssvcExploitation: String? = nil,
                ssvcAutomatable: String? = nil, kevAddedAt: Date? = nil, kevDueAt: Date? = nil,
                kevRansomware: Bool = false, epss: Double? = nil, epssPercentile: Double? = nil,
                solutions: String? = nil, workarounds: String? = nil, references: [String] = [], seenAt: Date? = nil) {
        self.id = id
        self.state = state
        self.assigner = assigner
        self.publishedAt = publishedAt
        self.updatedAt = updatedAt
        self.title = title
        self.summary = summary
        self.cvssScore = cvssScore
        self.cvssVector = cvssVector
        self.severity = severity
        self.ssvcExploitation = ssvcExploitation
        self.ssvcAutomatable = ssvcAutomatable
        self.kevAddedAt = kevAddedAt
        self.kevDueAt = kevDueAt
        self.kevRansomware = kevRansomware
        self.epss = epss
        self.epssPercentile = epssPercentile
        self.solutions = solutions
        self.workarounds = workarounds
        self.references = references
        self.seenAt = seenAt
    }
}

/// Where a finding's fixed version came from (spec §8, precedence top first).
public enum FixSource: String, Codable, Sendable, CaseIterable {
    case osv, ghsa, vendor, cnaRange, cnaSolutions, fieldReport, none

    public var label: String {
        switch self {
        case .osv: return "OSV"
        case .ghsa: return "GHSA"
        case .vendor: return "vendor advisory"
        case .cnaRange: return "CNA range"
        case .cnaSolutions: return "CNA solution text"
        case .fieldReport: return "field report (claimed)"
        case .none: return "none"
        }
    }
}

public enum FindingStatus: String, Codable, Sendable, CaseIterable {
    /// `mitigated`: the checkout's `.orchestrator/security-mitigations.json`
    /// names this vuln × package × installed version (`MitigationsFile`);
    /// the version is still installed, so it closes like `open` does.
    case open, fixing, fixed, ignored, mitigated
}

/// One vulnerability × one package version × one scope (checkout or this Mac).
public struct Finding: Hashable, Codable, Sendable, Identifiable {
    /// Stable: derived from scope + vuln + ecosystem + package + installed
    /// (`Finding.makeID`), so a rescan finds the same row again.
    public var id: String
    public var scope: InventoryScope
    /// The advisory or CVE that matched (`GHSA-…`, `GO-…`, `CVE-…`).
    public var vulnID: String
    public var cveID: String?
    public var ecosystem: Ecosystem
    public var package: String
    public var installed: String
    public var source: String
    public var depPath: String?
    public var direct: Bool
    public var fixed: String?
    public var fixSource: FixSource
    /// No fixed version known anywhere (`fixSource == .none`).
    public var noFix: Bool { fixed == nil }
    /// Matched by name only: the record states no usable version range.
    public var possible: Bool
    public var status: FindingStatus
    public var agentSessionID: UUID?
    public var ignoreReason: String?
    public var reviewAt: Date?
    /// The mitigation entry's note while `mitigated`.
    public var mitigation: String?
    /// The pull request the fix agent opened into the main branch
    /// (`cve_fix_opened`); the finding stays `fixing` until main no longer
    /// has the version.
    public var prURL: String?
    public var firstSeenAt: Date
    public var lastSeenAt: Date
    public var closedAt: Date?

    public init(scope: InventoryScope, vulnID: String, cveID: String?, ecosystem: Ecosystem, package: String,
                installed: String, source: String, depPath: String? = nil, direct: Bool = false,
                fixed: String? = nil, fixSource: FixSource = .none, possible: Bool = false,
                status: FindingStatus = .open, agentSessionID: UUID? = nil, ignoreReason: String? = nil,
                reviewAt: Date? = nil, mitigation: String? = nil, firstSeenAt: Date = Date(), lastSeenAt: Date = Date(),
                closedAt: Date? = nil, prURL: String? = nil) {
        self.id = Finding.makeID(scope: scope, vulnID: vulnID, ecosystem: ecosystem, package: package, installed: installed)
        self.scope = scope
        self.vulnID = vulnID
        self.cveID = cveID
        self.ecosystem = ecosystem
        self.package = package
        self.installed = installed
        self.source = source
        self.depPath = depPath
        self.direct = direct
        self.fixed = fixed
        self.fixSource = fixSource
        self.possible = possible
        self.status = status
        self.agentSessionID = agentSessionID
        self.ignoreReason = ignoreReason
        self.reviewAt = reviewAt
        self.mitigation = mitigation
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.closedAt = closedAt
        self.prURL = prURL
    }

    public static func makeID(scope: InventoryScope, vulnID: String, ecosystem: Ecosystem, package: String,
                              installed: String) -> String {
        let where_: String
        switch scope {
        case .checkout(let id, let path): where_ = "\(id.uuidString)|\(path)"
        case .thisMac: where_ = "mac"
        }
        return [where_, vulnID, ecosystem.rawValue, package, installed].joined(separator: "|")
    }
}

/// Grok's report on what X and the web say about one CVE (spec §7).
public struct FieldReport: Hashable, Codable, Sendable {
    public struct Fix: Hashable, Codable, Sendable {
        public enum ConfirmedBy: String, Codable, Sendable { case maintainer, thirdParty, none }
        public var versions: [String]
        public var links: [String]
        public var confirmedBy: ConfirmedBy
        public init(versions: [String] = [], links: [String] = [], confirmedBy: ConfirmedBy = .none) {
            self.versions = versions
            self.links = links
            self.confirmedBy = confirmedBy
        }
    }
    public struct Exploitation: Hashable, Codable, Sendable {
        public enum InTheWild: String, Codable, Sendable { case reported, none, unknown }
        public var poc: Bool
        public var inTheWild: InTheWild
        public init(poc: Bool = false, inTheWild: InTheWild = .unknown) {
            self.poc = poc
            self.inTheWild = inTheWild
        }
    }
    public struct Dispute: Hashable, Codable, Sendable {
        public var claim: String
        public var source: String?
        public init(claim: String, source: String? = nil) {
            self.claim = claim
            self.source = source
        }
    }
    /// The structured part, from the answer's last fenced `json` block; nil when
    /// Grok left it out or it didn't parse (the UI then shows `text` only).
    public struct Structured: Hashable, Codable, Sendable {
        public var summary: String
        public var fix: Fix
        public var mitigations: [String]
        public var exploitation: Exploitation
        public var disputes: [Dispute]
        public var xPosts: [String]
        public init(summary: String = "", fix: Fix = Fix(), mitigations: [String] = [],
                    exploitation: Exploitation = Exploitation(), disputes: [Dispute] = [], xPosts: [String] = []) {
            self.summary = summary
            self.fix = fix
            self.mitigations = mitigations
            self.exploitation = exploitation
            self.disputes = disputes
            self.xPosts = xPosts
        }
    }

    public var cveID: String
    public var createdAt: Date
    public var effort: String
    public var costUSD: Double?
    public var durationMS: Int?
    public var xPostCount: Int
    public var structured: Structured?
    /// The full answer (Markdown, untrusted web content).
    public var text: String
    public var grokSessionID: String?
    public var runFolder: String?
    /// The record's `updatedAt` this report was asked about (refresh rule).
    public var recordUpdatedAt: Date?

    public init(cveID: String, createdAt: Date = Date(), effort: String = "low", costUSD: Double? = nil,
                durationMS: Int? = nil, xPostCount: Int = 0, structured: Structured? = nil, text: String,
                grokSessionID: String? = nil, runFolder: String? = nil, recordUpdatedAt: Date? = nil) {
        self.cveID = cveID
        self.createdAt = createdAt
        self.effort = effort
        self.costUSD = costUSD
        self.durationMS = durationMS
        self.xPostCount = xPostCount
        self.structured = structured
        self.text = text
        self.grokSessionID = grokSessionID
        self.runFolder = runFolder
        self.recordUpdatedAt = recordUpdatedAt
    }
}

/// Source names for `feed_state` and the sync chips.
public enum FeedSource: String, Codable, Sendable, CaseIterable {
    case cveList, kev, nvd, osv, epss, thisMac
    /// Package registries: the newest release of each direct dependency
    /// (the outdated-dependency check).
    case releases
}

/// Every network call in this target goes through this, so tests inject canned
/// responses and nothing in the test suite touches the network unless a live
/// flag is set.
public protocol HTTPFetching: Sendable {
    /// Returns the body and response. Non-2xx is not thrown: callers read
    /// `statusCode` (304, 429 and 5xx all mean different things to a feed).
    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionFetcher: HTTPFetching {
    public init() {}
    public func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
