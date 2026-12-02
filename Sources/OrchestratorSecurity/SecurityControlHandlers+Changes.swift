import Foundation
import OrchestratorCore
import OrchestratorShared

// `cve_check_changes`: what a branch (a PR) does to a checkout's
// dependencies, and what is known about every version it brings in.
// `assess` is the vulnerability lookup it shares with `cve_check_package`:
// the local store's CNA / ADP rows plus live OSV (OSV wins for a CVE both
// name).

extension SecurityControlHandlers {
    /// Versions assessed per call; a larger change lists the rest as
    /// unchecked rather than holding the reviewer for minutes.
    static let maxAssessedChanges = 1500

    struct Assessment {
        /// Per item, in order: the vulnerability dicts `cve_check_package`
        /// returns.
        var vulnerabilities: [[[String: Any]]]
        var liveOSV: Bool
        var osvError: String?
    }

    /// Known vulnerabilities of each item's exact version: the store's
    /// records that name the package (fast path), then live OSV when wired
    /// (`checkPackagesLive` in one batch, else `checkPackageLive` each).
    static func assess(_ items: [InventoryItem], database: SecurityDatabase, hooks: SecurityHandlerHooks) async -> Assessment {
        var perItem = [[Finding]](repeating: [], count: items.count)

        // The local store, grouped per ecosystem so it is one query each.
        // No ecosystem filter on the rows: a CNA entry often has none, and
        // the matcher decides what applies exactly as a project scan does.
        for (_, indexes) in Dictionary(grouping: items.indices, by: { items[$0].ecosystem }) {
            let names = Array(Set(indexes.map { items[$0].name }))
            let rows = database.affected(packageNames: names)
            for (cveID, affectedRows) in Dictionary(grouping: rows, by: \.cveID).sorted(by: { $0.key > $1.key }) {
                guard let summary = database.summary(id: cveID) else { continue }
                for i in indexes {
                    perItem[i] += Matcher.fastPathFindings(cve: summary, affected: affectedRows.map(\.package), inventory: [items[i]])
                }
            }
        }

        // Live OSV. Its findings replace the store's for the same CVE.
        var liveOSV = false
        var osvError: String?
        var osvVulns: [String: OSVVulnerability] = [:]
        let live = items.indices.filter { items[$0].ecosystem.isOSVIndexed || items[$0].ecosystem.isAmazonLinux }
        if !live.isEmpty, hooks.checkPackagesLive != nil || hooks.checkPackageLive != nil {
            do {
                let liveItems = live.map { items[$0] }
                var results: [[OSVVulnerability]]
                if let batch = hooks.checkPackagesLive {
                    results = try await batch(liveItems)
                } else {
                    results = []
                    for item in liveItems { results.append(try await hooks.checkPackageLive!(item.ecosystem, item.name, item.version)) }
                }
                liveOSV = true
                for (i, vulns) in zip(live, results) {
                    for v in vulns { osvVulns[v.id] = v }
                    let osvFindings = Matcher.osvFindings(for: items[i], vulns: vulns)
                    let covered = Set(osvFindings.compactMap(\.cveID))
                    perItem[i].removeAll { $0.cveID.map(covered.contains) ?? false }
                    perItem[i] += osvFindings
                }
            } catch {
                osvError = (error as? CommandError)?.message ?? (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }

        let summaries = summariesByID(database, cveIDs: perItem.flatMap { $0.compactMap(\.cveID) })
        let dicts = perItem.map { findings -> [[String: Any]] in
            var seen = Set<String>()
            return findings.filter { seen.insert($0.vulnID).inserted }.map { f in
                let summary = summaries[f.cveID ?? ""]
                // Compact like a finding row: only the flags that are set.
                var d: [String: Any] = ["id": f.vulnID, "from": osvVulns[f.vulnID] != nil ? "osv" : "store"]
                if let cve = f.cveID, cve != f.vulnID { d["cve_id"] = cve }
                if let fixed = f.fixed {
                    d["fixed"] = fixed
                    if f.fixSource != .osv && f.fixSource != .ghsa { d["fix_source"] = f.fixSource.rawValue }
                } else if !f.possible {
                    d["no_fix"] = true
                }
                if f.possible { d["possible"] = true }
                if summary?.isKEV == true { d["kev"] = true }
                if let sev = summary?.severity ?? osvVulns[f.vulnID]?.severity { d["severity"] = sev.label.lowercased() }
                if let score = summary?.cvssScore ?? osvVulns[f.vulnID]?.cvssScore { d["cvss_score"] = score }
                let text = summary.map { $0.title.isEmpty ? $0.summary : $0.title } ?? osvVulns[f.vulnID]?.summary ?? ""
                d["summary"] = clip(text, titleLimit)
                return d
            }
        }
        return Assessment(vulnerabilities: dicts, liveOSV: liveOSV, osvError: osvError)
    }

    // MARK: cve_check_changes

    /// `base` (required: the PR's base_sha from `pr_context`, a branch, a
    /// SHA), `head` (default `HEAD`), `checkout` (default the caller's
    /// directory; any path inside the repository). Every added / moved
    /// version is assessed; an upgrade also says what it resolves (the old
    /// version's vulnerabilities the new one no longer has).
    @MainActor
    static func checkChanges(_ req: Request, _ ctx: CommandContext, database: SecurityDatabase, hooks: SecurityHandlerHooks) async throws -> AnyCodable? {
        let args = req.args ?? [:]
        guard let base = args["base"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty else {
            throw CommandError("base required — the commit the branch starts from (a PR reviewer: base_sha from pr_context)")
        }
        let head = args["head"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "HEAD"
        let repo: String
        if let given = args["checkout"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            repo = normalize(given)
        } else if let sid = ctx.sessionID, let cwd = hooks.callerCwd(sid) {
            repo = normalize(cwd)
        } else {
            throw CommandError("checkout required — no caller directory to start from")
        }
        let set: DependencyChangeSet
        do {
            set = try await DependencyChanges.between(repo: repo, base: base, head: head)
        } catch {
            throw CommandError((error as? LockfileParseError).map { "\($0)" } ?? error.localizedDescription)
        }
        return AnyCodable(await report(set, database: database, hooks: hooks))
    }

    /// The tool's JSON for one change set (split out for the tests).
    static func report(_ set: DependencyChangeSet, database: SecurityDatabase, hooks: SecurityHandlerHooks) async -> [String: Any] {
        let incoming = set.changes.filter { $0.to != nil }
        let assessed = Array(incoming.prefix(maxAssessedChanges))
        let unchecked = incoming.dropFirst(maxAssessedChanges)
        // The new versions, then the old versions of the moved ones.
        let moved = assessed.filter { $0.from != nil && $0.kind != .added }
        let items = assessed.map { item($0, version: $0.to!, repo: set.repo) } + moved.map { item($0, version: $0.from!, repo: set.repo) }
        let assessment = await assess(items, database: database, hooks: hooks)
        let newVulns = Array(assessment.vulnerabilities.prefix(assessed.count))
        var oldVulns: [String: [[String: Any]]] = [:]
        for (change, vulns) in zip(moved, assessment.vulnerabilities.dropFirst(assessed.count)) { oldVulns[key(change)] = vulns }

        var flagged: [[String: Any]] = []
        var clean: [String] = []
        var images: [[String: Any]] = []
        var kevCount = 0, severe = 0, introduced = 0, resolvedCount = 0
        for (change, vulns) in zip(assessed, newVulns) {
            if change.ecosystem == .dockerImage {
                images.append(changeDict(change))
                continue
            }
            let ids = Set(vulns.compactMap { ($0["cve_id"] as? String) ?? ($0["id"] as? String) })
            let resolved = (oldVulns[key(change)] ?? []).filter { v in
                !ids.contains((v["cve_id"] as? String) ?? (v["id"] as? String) ?? "")
            }
            guard !vulns.isEmpty || !resolved.isEmpty else {
                clean.append(changeLine(change))
                continue
            }
            var d = changeDict(change)
            if !vulns.isEmpty { d["vulnerabilities"] = vulns }
            if !resolved.isEmpty {
                d["resolves"] = resolved.map { v -> [String: Any] in
                    var r: [String: Any] = ["id": v["id"] ?? ""]
                    for k in ["cve_id", "severity", "kev"] { if let x = v[k] { r[k] = x } }
                    return r
                }
            }
            flagged.append(d)
            introduced += vulns.isEmpty ? 0 : 1
            resolvedCount += resolved.count
            kevCount += vulns.filter { $0["kev"] as? Bool == true }.count
            severe += vulns.filter { ["critical", "high"].contains($0["severity"] as? String ?? "") }.count
        }
        let removed = set.changes.filter { $0.kind == .removed }

        var verdict: String
        if introduced == 0 {
            verdict = incoming.isEmpty ? "the branch changes no dependency versions"
                : "no known vulnerability in the \(assessed.count) dependency version\(assessed.count == 1 ? "" : "s") this branch brings in"
            if !assessment.liveOSV { verdict += " (local store only: OSV was not asked)" }
        } else {
            verdict = "\(introduced) dependency version\(introduced == 1 ? "" : "s") brought in by this branch \(introduced == 1 ? "has" : "have") known vulnerabilities"
            if kevCount > 0 { verdict += ", \(kevCount) known exploited (KEV)" }
            if severe > 0 { verdict += ", \(severe) critical/high" }
        }
        if resolvedCount > 0 { verdict += "; upgrades resolve \(resolvedCount) known vulnerabilit\(resolvedCount == 1 ? "y" : "ies")" }

        var out: [String: Any] = [
            "repo": set.repo,
            "base": set.base,
            "head": set.head,
            "verdict": verdict,
            "changes": flagged,
            "clean": clean,
            "counts": [
                "added": set.changes.filter { $0.kind == .added }.count,
                "upgraded": set.changes.filter { $0.kind == .upgraded }.count,
                "downgraded": set.changes.filter { $0.kind == .downgraded }.count,
                "removed": removed.count,
                "with_vulnerabilities": introduced,
                "direct": incoming.filter(\.direct).count,
            ],
            "files": ["base": set.baseFiles, "head": set.headFiles],
            "live_osv": assessment.liveOSV,
        ]
        if !images.isEmpty {
            out["images"] = images
            out["images_note"] = "Image tags have no advisories of their own; the OS packages of a locally pulled image show in cve_project_findings after a scan."
        }
        if !removed.isEmpty { out["removed"] = removed.map(changeLine) }
        if !unchecked.isEmpty { out["unchecked"] = unchecked.map(changeLine) }
        if !set.problems.isEmpty { out["problems"] = set.problems.map { "\($0.source): \($0.message)" } }
        if let e = assessment.osvError { out["osv_error"] = e }
        return out
    }

    private static func item(_ c: DependencyChange, version: String, repo: String) -> InventoryItem {
        InventoryItem(scope: .thisMac, source: c.source, ecosystem: c.ecosystem, name: c.name, version: version,
                      direct: c.direct, depPath: c.depPath)
    }

    private static func key(_ c: DependencyChange) -> String { "\(c.ecosystem.rawValue)|\(c.name)|\(c.to ?? "")" }

    private static func changeDict(_ c: DependencyChange) -> [String: Any] {
        var d: [String: Any] = ["ecosystem": c.ecosystem.rawValue, "name": c.name, "change": c.kind.rawValue,
                                "source": c.source, "direct": c.direct]
        if let from = c.from { d["from"] = from }
        if let to = c.to { d["to"] = to }
        if let path = c.depPath { d["dep_path"] = path }
        return d
    }

    /// `npm undici 6.19.8 → 6.21.1 (pnpm-lock.yaml, direct)`.
    private static func changeLine(_ c: DependencyChange) -> String {
        let versions: String
        switch (c.from, c.to) {
        case (let f?, let t?): versions = "\(f) → \(t)"
        case (nil, let t?): versions = "\(t) (new)"
        case (let f?, nil): versions = "\(f) (removed)"
        default: versions = ""
        }
        return "\(c.ecosystem.rawValue) \(c.name) \(versions) (\(c.source)\(c.direct ? ", direct" : ""))"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
