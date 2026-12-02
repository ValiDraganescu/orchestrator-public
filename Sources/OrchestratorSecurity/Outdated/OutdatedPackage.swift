import Foundation

// Which installed dependencies are behind their newest stable release:
// the inventory of a scope (main's report) joined with `package_releases`.
// Computed at query time, never stored, so a rescan or a registry pass
// shows at once and nothing needs closing.

/// How far behind: what the upgrade risks.
public enum UpdateKind: String, Codable, Sendable, CaseIterable, Comparable {
    /// The first number moved, or the second while the first is 0 (`0.x`
    /// minors break under semver), or the module moved (`/v2`).
    case major
    case minor
    case patch

    private var rank: Int {
        switch self {
        case .major: return 0
        case .minor: return 1
        case .patch: return 2
        }
    }
    /// Major sorts first.
    public static func < (a: UpdateKind, b: UpdateKind) -> Bool { a.rank < b.rank }

    public var label: String { rawValue }
}

/// One dependency of a scope that has a newer stable release.
public struct OutdatedPackage: Hashable, Codable, Sendable, Identifiable {
    public var ecosystem: Ecosystem
    public var name: String
    public var installed: String
    public var latest: String
    public var kind: UpdateKind
    /// When `latest` came out, when the registry says.
    public var publishedAt: Date?
    /// The name to move to for the new major (Go's `/v2` module path).
    public var movedTo: String?
    /// Lockfiles that pin it (`pnpm-lock.yaml`, `web/package-lock.json`).
    public var sources: [String]
    public var direct: Bool
    public var depPath: String?
    /// Open vulnerability findings on the installed version.
    public var openFindings: Int

    public var id: String { "\(ecosystem.rawValue)|\(name)|\(installed)" }

    public init(ecosystem: Ecosystem, name: String, installed: String, latest: String, kind: UpdateKind,
                publishedAt: Date? = nil, movedTo: String? = nil, sources: [String], direct: Bool,
                depPath: String? = nil, openFindings: Int = 0) {
        self.ecosystem = ecosystem
        self.name = name
        self.installed = installed
        self.latest = latest
        self.kind = kind
        self.publishedAt = publishedAt
        self.movedTo = movedTo
        self.sources = sources
        self.direct = direct
        self.depPath = depPath
        self.openFindings = openFindings
    }
}

/// What one scope's outdated check found, for the page and `cve_outdated`.
public struct OutdatedReport: Equatable, Sendable {
    public var packages: [OutdatedPackage]
    /// Tracked packages (direct + SwiftPM in a supported ecosystem).
    public var tracked: Int
    /// Tracked packages whose registry was never read or failed last time.
    public var unknown: Int
    /// The oldest registry answer behind the report (nil = none yet).
    public var checkedAt: Date?
    /// A few registry errors, `name: message`.
    public var errors: [String]

    public init(packages: [OutdatedPackage] = [], tracked: Int = 0, unknown: Int = 0, checkedAt: Date? = nil, errors: [String] = []) {
        self.packages = packages
        self.tracked = tracked
        self.unknown = unknown
        self.checkedAt = checkedAt
        self.errors = errors
    }

    public static let empty = OutdatedReport()

    public func count(_ kind: UpdateKind) -> Int { packages.filter { $0.kind == kind }.count }
}

public enum Outdated {
    /// The inventory rows whose latest release is worth tracking: a direct
    /// dependency (the one an upgrade bumps) in an ecosystem with a
    /// registry, plus every SwiftPM pin (Package.resolved records no
    /// manifest, so nothing there reads as direct). Versions that are not
    /// versions (`link:`, `workspace:`, a git hash, `file:`) are left out.
    public static func isTracked(_ item: InventoryItem) -> Bool {
        guard PackageRegistryClient.supported.contains(item.ecosystem) else { return false }
        guard item.direct || item.ecosystem == .swiftURL else { return false }
        if item.ecosystem == .go && (item.name == "stdlib" || item.name == "toolchain") { return false }
        return looksLikeVersion(item.version)
    }

    static func looksLikeVersion(_ v: String) -> Bool {
        var s = Substring(v)
        if s.hasPrefix("v") || s.hasPrefix("V") { s = s.dropFirst() }
        return s.first?.isNumber == true && !s.contains(":") && !s.contains("/")
    }

    /// The scope's outdated packages, one row per `(ecosystem, name,
    /// installed)` (a package pinned by two lockfiles lists both), major
    /// first then by name.
    public static func report(inventory: [InventoryItem], releases: [PackageKey: LatestRelease],
                              openFindings: [Finding] = []) -> OutdatedReport {
        let tracked = inventory.filter(isTracked)
        var keys = Set<PackageKey>()
        for item in tracked { keys.insert(PackageKey(ecosystem: item.ecosystem, name: item.name)) }
        let findingCounts = Dictionary(grouping: openFindings, by: { "\($0.ecosystem.rawValue)|\($0.package)|\($0.installed)" }).mapValues(\.count)

        var rows: [String: OutdatedPackage] = [:]
        var order: [String] = []
        for item in tracked {
            guard let release = releases[PackageKey(ecosystem: item.ecosystem, name: item.name)], let latest = release.latest,
                  let kind = kind(installed: item.version, latest: latest, ecosystem: item.ecosystem, moved: release.movedTo != nil) else { continue }
            let id = "\(item.ecosystem.rawValue)|\(item.name)|\(item.version)"
            if var row = rows[id] {
                if !row.sources.contains(item.source) { row.sources.append(item.source) }
                row.direct = row.direct || item.direct
                rows[id] = row
                continue
            }
            order.append(id)
            rows[id] = OutdatedPackage(ecosystem: item.ecosystem, name: item.name, installed: item.version, latest: latest, kind: kind,
                                       publishedAt: release.publishedAt, movedTo: release.movedTo, sources: [item.source],
                                       direct: item.direct, depPath: item.depPath, openFindings: findingCounts[id] ?? 0)
        }
        let packages = order.compactMap { rows[$0] }.sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            return a.name.lowercased() < b.name.lowercased()
        }
        let known = keys.compactMap { releases[$0] }
        let errors = known.filter { $0.latest == nil }.sorted { $0.name < $1.name }.prefix(5).map { "\($0.name): \($0.error ?? "unknown")" }
        return OutdatedReport(packages: packages, tracked: keys.count,
                              unknown: keys.filter { releases[$0]?.latest == nil }.count,
                              checkedAt: known.map(\.checkedAt).min(), errors: Array(errors))
    }

    /// nil when `installed` is the latest or newer (a pre-release past the
    /// stable line); else how big the step is.
    public static func kind(installed: String, latest: String, ecosystem: Ecosystem, moved: Bool = false) -> UpdateKind? {
        if moved { return .major }
        guard VersionCompare.compare(installed, latest, ecosystem: ecosystem) == .orderedAscending else { return nil }
        let a = numbers(installed), b = numbers(latest)
        let a0 = a.first ?? 0, b0 = b.first ?? 0
        if a0 != b0 { return .major }
        let a1 = a.count > 1 ? a[1] : 0, b1 = b.count > 1 ? b[1] : 0
        if a1 != b1 { return a0 == 0 ? .major : .minor }
        return .patch
    }

    /// The leading dotted numbers: `v1.22.3-rc.1` → [1, 22, 3]; an epoch
    /// (`1:2.3`) is dropped.
    static func numbers(_ v: String) -> [Int] {
        var s = Substring(v)
        if let colon = s.firstIndex(of: ":") { s = s[s.index(after: colon)...] }
        if s.hasPrefix("v") || s.hasPrefix("V") { s = s.dropFirst() }
        var out: [Int] = []
        for part in s.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix { $0.isNumber }
            guard let n = Int(digits) else { break }
            out.append(n)
            if digits.count != part.count { break }
        }
        return out
    }
}
