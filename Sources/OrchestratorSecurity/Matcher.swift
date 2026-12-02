import Foundation

// Inventory × vulnerabilities → findings (spec §8, §8b, §8c). Pure
// functions: the store feeds them rows and persists what comes back.
//
// Two paths produce findings:
// 1. OSV (`osvFindings`): the advisories `querybatch` returned for one
//    inventory row. Complete and historical; OSV's ranges are trusted.
// 2. Fast path (`fastPathFindings`): one CVE record the feed just upserted,
//    against every inventory row, matched by package name / purl / product.
// `merge` reconciles the two (OSV wins), `closing` retires findings whose
// version left the inventory, `watchlistMatches` is for §8c.
public enum Matcher {
    /// Bumped when a change to the matching rules can turn a stored finding
    /// false (or change its fix): the engine then re-checks the stored
    /// CNA findings once (`recheckStoredFindings`).
    /// 2: ecosystem ranges beat a CNA's one range; per-line CNA text ranges.
    public static let revision = 2

    // MARK: OSV path

    /// Findings for one inventory row from the OSV advisories that hit it.
    /// One finding per advisory whose `affected` lists this package at this
    /// version; `fixed` is the lowest `fixed` event above the installed
    /// version, `fixSource` `.ghsa` for `GHSA-…` ids, `.osv` otherwise.
    public static func osvFindings(for item: InventoryItem, vulns: [OSVVulnerability], now: Date = Date()) -> [Finding] {
        let scheme = item.ecosystem.versionScheme
        var out: [Finding] = []
        for vuln in vulns where vuln.withdrawn == nil {
            let mine = vuln.affected.filter { a in
                guard let eco = a.ecosystem, item.ecosystem.covers(eco) else { return false }
                return samePackageName(a.package, item.name, ecosystem: item.ecosystem)
            }
            guard !mine.isEmpty else { continue }
            let affects = mine.contains { $0.affects(version: item.version, scheme: scheme) }
            // OSV said it hits, so an entry with no evaluable range (GIT
            // only) still counts, but as a name-only match.
            let evaluable = mine.contains(where: \.hasUsableRange)
            guard affects || !evaluable else { continue }
            let fix = resolveFix(installed: item.version, scheme: scheme, affected: mine)
            out.append(Finding(
                scope: item.scope, vulnID: vuln.id, cveID: vuln.cveID, ecosystem: item.ecosystem, package: item.name,
                installed: item.version, source: item.source, depPath: item.depPath, direct: item.direct,
                fixed: fix.fixed, fixSource: fix.source, possible: !evaluable,
                firstSeenAt: now, lastSeenAt: now))
        }
        return out
    }

    // MARK: Fast path

    /// One CVE record against every inventory row. `affected` is the
    /// record's CNA + ADP entries (plus any OSV/GHSA entries already
    /// known for the CVE, which then win the fix). Package rows match by
    /// package name (with the ecosystem hint), purl, or normalized product
    /// name; Nix / Homebrew rows match through `NixAliases`. A name match
    /// with no usable range is a `possible` finding.
    public static func fastPathFindings(cve: CVESummary, affected: [AffectedPackage], inventory: [InventoryItem],
                                        fieldReport: FieldReport? = nil, now: Date = Date()) -> [Finding] {
        guard cve.state != "REJECTED" else { return [] }
        var out: [Finding] = []
        var seen = Set<String>()
        for item in inventory {
            // Distro packages carry backported fixes under the distro's own
            // version (glibc 2.36-9+deb12u14 has upstream 2.39's fix), so an
            // upstream CNA range says nothing about them: OSV's distro
            // advisories are their only source.
            if item.ecosystem.isDistro { continue }
            let kinds = affected.compactMap { a in Matcher.match(a, item: item).map { (a, $0) } }
            guard !kinds.isEmpty else { continue }
            let matches = kinds.map(\.0)
            // Matched only through a CNA's bare product name (no package
            // name, purl or ecosystem): a guess about a different world
            // (Drupal "core" is not npm's `@babel/core`), so never more than
            // possible, and possible never pages.
            let onlyByProduct = kinds.allSatisfy { $0.1 == .product }
            // `latest`, `alpine`, `stable`: an image tag that is not a version.
            let unversioned = item.ecosystem == .dockerImage && !(item.version.first?.isNumber ?? false)
            let scheme = item.ecosystem.versionScheme
            let usable = matches.filter { $0.hasUsableRange }
            // The ecosystem's own ranges (GHSA / OSV / a vendor feed) are
            // per release line; a CNA range ("through 5.0.7", "< 14.0.0")
            // spans every line, so it only decides when they are absent.
            let curated = usable.filter(\.isCurated)
            let judges = curated.isEmpty ? usable : curated
            let hit: Bool
            let possible: Bool
            if usable.isEmpty || unversioned {
                hit = true
                possible = true
            } else {
                hit = judges.contains { $0.affects(version: item.version, scheme: scheme) }
                possible = onlyByProduct && curated.isEmpty
            }
            guard hit else { continue }
            var fix = resolveFix(installed: item.version, scheme: scheme, affected: curated.isEmpty ? matches : curated,
                                 solutions: cve.solutions, fieldReport: fieldReport)
            // A name-only match never offers a jump to another major line:
            // the CNA's one range doesn't say the old lines carry the bug.
            if possible, let fixed = fix.fixed, !sameReleaseLine(item.version, fixed, scheme: scheme) {
                fix.fixed = nil
                fix.source = .none
            }
            let finding = Finding(
                scope: item.scope, vulnID: cve.id, cveID: cve.id, ecosystem: item.ecosystem, package: item.name,
                installed: item.version, source: item.source, depPath: item.depPath, direct: item.direct,
                fixed: fix.fixed, fixSource: fix.source, possible: possible, firstSeenAt: now, lastSeenAt: now)
            if seen.insert(finding.id).inserted { out.append(finding) }
        }
        return out
    }

    /// How an affected entry names an inventory row: by its package (a
    /// package name, purl, or Nix / Homebrew alias with the vendor checked)
    /// or only by a CNA's bare product name.
    public enum MatchKind: Equatable, Sendable { case package, product }

    /// Does this affected entry name the inventory row's package?
    static func matches(_ a: AffectedPackage, item: InventoryItem) -> Bool {
        match(a, item: item) != nil
    }

    static func match(_ a: AffectedPackage, item: InventoryItem) -> MatchKind? {
        if item.ecosystem == .nix || item.ecosystem == .homebrew {
            return matchesByProduct(a, item: item) ? .package : nil
        }
        if let purl = a.purl.flatMap(PackageURL.init) {
            if let eco = purl.ecosystem, eco.family != item.ecosystem.family { return nil }
            if samePackageName(purl.packageName, item.name, ecosystem: item.ecosystem) { return .package }
        }
        if let package = a.package, !package.isEmpty {
            let hinted = affectedEcosystem(a)
            if let hinted, hinted.family != item.ecosystem.family { return nil }
            if samePackageName(package, item.name, ecosystem: item.ecosystem) { return .package }
            // GitHub's CNA writes `packageName: "nodejs/undici"` with a
            // github.com collection URL: the repo's last component is the
            // package for SwiftURL / Go rows and for an unscoped npm name
            // (never for `@scope/name`: `vitejs/vite` is not `@tailwindcss/vite`).
            if hinted != nil, normalizedProduct(lastComponent(package)) == normalizedProduct(unscopedName(item)) {
                return .package
            }
        }
        if let product = a.product, !product.isEmpty, a.purl == nil, (a.package ?? "").isEmpty {
            // The whole name: Drupal's product "core" must not match `@aws-sdk/core`.
            return normalizedProduct(product) == normalizedProduct(unscopedName(item)) ? .product : nil
        }
        return nil
    }

    /// The row's name for a last-component comparison: the repo's last
    /// component for URL-named ecosystems, the full name otherwise (a scoped
    /// npm name keeps its scope, so it can only match itself).
    static func unscopedName(_ item: InventoryItem) -> String {
        if item.ecosystem == .swiftURL || item.ecosystem == .go || item.ecosystem == .dockerImage {
            return lastComponent(item.name)
        }
        return item.name
    }

    /// §8b: a Nix / Homebrew row against the CNA's `vendor` / `product`,
    /// through the alias table. A vendor on the alias must match when the
    /// record states one (`n/a` and empty count as unstated).
    static func matchesByProduct(_ a: AffectedPackage, item: InventoryItem) -> Bool {
        // An entry about another ecosystem's package (OSV's Debian `perl`,
        // a CNA purl for npm) is not about the Nix / Homebrew build: its
        // versions (5.42.3-1) would be taken as the fix.
        if a.purl != nil || affectedEcosystem(a) != nil || a.source == .osv || a.source == .ghsa { return false }
        let product = normalizedProduct(a.product ?? a.package ?? "")
        guard !product.isEmpty else { return false }
        let vendor = a.vendor.map(normalizedProduct).flatMap { $0 == "n/a" || $0 == "na" || $0.isEmpty ? nil : $0 }
        for cpe in NixAliases.cpeProducts(for: item.name, ecosystem: item.ecosystem) {
            guard normalizedProduct(cpe.product) == product else { continue }
            if let want = cpe.vendor.map(normalizedProduct), let vendor, want != vendor { continue }
            return true
        }
        return false
    }

    /// The ecosystem an affected entry is about, with a CNA's
    /// `collectionURL` (stored in `ecosystem` when it isn't a known name)
    /// translated.
    static func affectedEcosystem(_ a: AffectedPackage) -> Ecosystem? {
        guard let raw = a.ecosystem?.rawValue else { return nil }
        if raw.contains("://") || raw.contains(".") && raw.contains("/") { return ecosystemHint(collectionURL: raw) }
        if raw.lowercased().hasPrefix("http") { return ecosystemHint(collectionURL: raw) }
        return a.ecosystem
    }

    /// CVE JSON 5 `collectionURL` → OSV ecosystem (spec §8).
    public static func ecosystemHint(collectionURL: String) -> Ecosystem? {
        guard let host = URL(string: collectionURL)?.host?.lowercased()
                ?? collectionURL.split(separator: "/").first.map({ $0.lowercased() }) else { return nil }
        switch host {
        case "registry.npmjs.org", "www.npmjs.com", "npmjs.com", "npmjs.org": return .npm
        case "pypi.org", "pypi.python.org", "files.pythonhosted.org": return .pypi
        case "crates.io": return .crates
        case "rubygems.org": return .rubyGems
        case "packagist.org", "repo.packagist.org": return .packagist
        case "pkg.go.dev", "proxy.golang.org", "golang.org", "go.googlesource.com": return .go
        case "github.com", "www.github.com": return .swiftURL   // a repo URL: Swift packages and Go modules both live there
        default: return nil
        }
    }

    /// Name equality per ecosystem: npm scoped names are case-sensitive
    /// in theory but lowercase in practice; PyPI normalizes `_`/`-`/`.`
    /// to `-` (PEP 503); Swift and Go names are URLs / module paths
    /// compared without scheme, `www.` or `.git`.
    static func samePackageName(_ a: String?, _ b: String, ecosystem: Ecosystem) -> Bool {
        guard let a, !a.isEmpty else { return false }
        switch ecosystem.versionScheme {
        case .pep440: return pep503(a) == pep503(b)
        case .go: return normalizedURL(a) == normalizedURL(b)
        default:
            if ecosystem == .swiftURL { return normalizedURL(a) == normalizedURL(b) }
            return a.lowercased() == b.lowercased()
        }
    }

    static func pep503(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[-_.]+"#, with: "-", options: .regularExpression)
    }

    static func normalizedURL(_ s: String) -> String {
        var s = s.lowercased()
        for prefix in ["https://", "http://", "ssh://git@", "git@", "www."] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        if s.hasSuffix(".git") { s.removeLast(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// `Node.js` → `nodejs`, `xz_utils` → `xzutils`, `php-src` → `phpsrc`.
    static func normalizedProduct(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "/" }
    }

    static func lastComponent(_ s: String) -> String {
        let trimmed = normalizedURL(s)
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    // MARK: Fix source

    public struct FixResolution: Equatable, Sendable {
        /// The version to bump to; nil when no source states one.
        public var fixed: String?
        public var source: FixSource
        /// The CNA's `solutions` text when it is all there is.
        public var solutionsText: String?
        /// Versions the field report claims (a hint, never `fixed`).
        public var fieldReportVersions: [String]
    }

    /// Precedence (spec §8): osv → ghsa → vendor (ALAS) → cnaRange → cnaSolutions (text
    /// only) → fieldReport (hint only) → none. `fixed` is only ever set by
    /// the first four; a version from OSV that is below the installed
    /// one is skipped (the installed version is in a later, unfixed
    /// branch), which falls through to the next source.
    public static func resolveFix(installed: String, scheme: VersionScheme, affected: [AffectedPackage],
                                  solutions: String? = nil, fieldReport: FieldReport? = nil) -> FixResolution {
        let order: [(FixSource, (AffectedPackage.Source) -> Bool)] = [
            (.osv, { $0 == .osv }),
            (.ghsa, { $0 == .ghsa }),
            (.vendor, { $0 == .vendor }),
            (.cnaRange, { $0 == .cna || $0 == .adp || $0 == .nvd }),
        ]
        let reportVersions = fieldReport?.structured?.fix.versions ?? []
        for (source, accepts) in order {
            let entries = affected.filter { accepts($0.source) }
            // The fix of the range the installed version sits in (1.1.12 →
            // 1.1.17, not the 2.x line's 2.1.3); any later fix otherwise.
            let containing = entries.compactMap { $0.fixInContainingRange(of: installed, scheme: scheme) }
            let candidates = containing.isEmpty ? entries.compactMap { $0.lowestFixed(above: installed, scheme: scheme) } : containing
            if let best = candidates.min(by: { VersionCompare.isLess($0, $1, scheme: scheme) }) {
                return FixResolution(fixed: best, source: source, solutionsText: nil, fieldReportVersions: reportVersions)
            }
        }
        if let text = solutions?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return FixResolution(fixed: nil, source: .cnaSolutions, solutionsText: text, fieldReportVersions: reportVersions)
        }
        if !reportVersions.isEmpty {
            return FixResolution(fixed: nil, source: .fieldReport, solutionsText: nil, fieldReportVersions: reportVersions)
        }
        return FixResolution(fixed: nil, source: .none, solutionsText: nil, fieldReportVersions: [])
    }

    /// Same major version (semver / Go / PEP 440: the first number; a 0.x
    /// line also needs the same minor). Schemes without a numeric major
    /// (distro, rpm) are always the same line.
    static func sameReleaseLine(_ a: String, _ b: String, scheme: VersionScheme) -> Bool {
        func parts(_ v: String) -> [Int] {
            let core = v.drop { !$0.isNumber }
            return core.split(whereSeparator: { !$0.isNumber }).prefix(2).compactMap { Int($0) }
        }
        let pa = parts(a), pb = parts(b)
        guard let ma = pa.first, let mb = pb.first else { return true }
        if ma != mb { return false }
        if ma == 0, pa.count > 1, pb.count > 1 { return pa[1] == pb[1] }
        return true
    }

    // MARK: Merge

    /// When the OSV path and the fast path both report the same CVE for the
    /// same package row, OSV's finding wins (its ranges and fixes are
    /// curated per ecosystem); the CNA finding is dropped. Fast-path
    /// findings for CVEs OSV doesn't know stay.
    public static func merge(osv: [Finding], cna: [Finding]) -> [Finding] {
        let covered = Set(osv.compactMap { f -> String? in
            guard let cve = f.cveID else { return nil }
            return rowKey(f) + "|" + cve
        })
        let kept = cna.filter { f in
            guard let cve = f.cveID else { return true }
            return !covered.contains(rowKey(f) + "|" + cve)
        }
        return osv + kept
    }

    private static func rowKey(_ f: Finding) -> String {
        Finding.makeID(scope: f.scope, vulnID: "", ecosystem: f.ecosystem, package: f.package, installed: f.installed)
    }

    // MARK: Closing

    /// After a rescan of one scope: findings whose `(ecosystem, package,
    /// installed)` is no longer in that scope's inventory go `fixed` with
    /// `closedAt = now`; the ones still present get `lastSeenAt` bumped and
    /// name a file that still has the version (`source`, `depPath`).
    /// Mitigated findings close the same way (the version left). Ignored
    /// and already-closed findings are returned untouched. Findings
    /// of other scopes are returned untouched too (a finding is per
    /// checkout: fixing a worktree never closes main's).
    public static func closing(previous: [Finding], inventory: [InventoryItem], scope: InventoryScope,
                               now: Date = Date()) -> [Finding] {
        var present: [String: [InventoryItem]] = [:]
        for item in inventory where item.scope == scope {
            present[rowKey(ecosystem: item.ecosystem, name: item.name, version: item.version), default: []].append(item)
        }
        return previous.map { f in
            guard f.scope == scope else { return f }
            var f = f
            switch f.status {
            case .ignored, .fixed:
                return f
            case .open, .fixing, .mitigated:
                if let rows = present[rowKey(ecosystem: f.ecosystem, name: f.package, version: f.installed)] {
                    f.lastSeenAt = now
                    // A finding is per version, not per file: when the file it
                    // was first seen in moved on (postgres:18 pulled anew) and
                    // another still has the version (valkey:8), it names that one.
                    if let row = rows.first(where: { $0.source == f.source }) ?? rows.first {
                        f.source = row.source
                        f.depPath = row.depPath
                        f.direct = row.direct
                    }
                } else {
                    f.status = .fixed
                    f.closedAt = now
                }
                return f
            }
        }
    }

    private static func rowKey(ecosystem: Ecosystem, name: String, version: String) -> String {
        "\(ecosystem.rawValue)|\(name.lowercased())|\(version)"
    }

    // MARK: Watchlist

    /// §8c: the watchlist terms that occur, case-insensitively and as whole
    /// words, in the record's vendor / product names, title or summary.
    public static func watchlistMatches(terms: [String], cve: CVESummary, affected: [AffectedPackage]) -> [String] {
        var haystack = [cve.title, cve.summary]
        for a in affected { haystack += [a.vendor, a.product, a.package].compactMap { $0 } }
        let text = haystack.joined(separator: "\n")
        return terms.filter { term in
            let t = term.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return false }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: t) + "(?![\\p{L}\\p{N}])"
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
