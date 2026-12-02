import Foundation
import OrchestratorCore
import OrchestratorShared

// What the cve_* tools put on the wire. Agents read every byte of it, so
// it is compact on purpose: a finding is one short row (only the flags
// that are set), a record's affected entries are one line per range with
// the vendor-product noise counted, not listed, and every list that can
// grow has a limit and says how to narrow it. Keep it that way: a new
// field goes in only when an agent acts on it.
extension SecurityControlHandlers {
    static let titleLimit = 90
    static let summaryLimit = 600
    static let noteLimit = 160
    static let referenceLimit = 3
    static let defaultFindingLimit = 50
    static let maxFindingLimit = 500

    // MARK: Findings

    /// A finding's id within its report: `vuln|ecosystem|package|installed`
    /// (the full id minus the project and checkout). Every `finding_id`
    /// argument takes it or the full id (`findFinding`).
    static func findingRef(_ f: Finding) -> String {
        let scopePrefix: String
        switch f.scope {
        case .checkout(let id, let path): scopePrefix = "\(id.uuidString)|\(path)|"
        case .thisMac: scopePrefix = "mac|"
        }
        return f.id.hasPrefix(scopePrefix) ? String(f.id.dropFirst(scopePrefix.count)) : f.id
    }

    /// The finding a `finding_id` names: the full id, or a short one
    /// (`findingRef`) looked up in the main checkout first, then the
    /// project's other checkouts.
    @MainActor
    static func findFinding(_ raw: String, ctx: CommandContext, database: SecurityDatabase, hooks: SecurityHandlerHooks) -> Finding? {
        if let f = database.finding(id: raw) { return f }
        var checkouts = hooks.projectCheckouts(ctx.projectID).map(normalize)
        for scope in database.inventoryScopes() {
            if case .checkout(let pid, let path) = scope, pid == ctx.projectID, !checkouts.contains(path) { checkouts.append(path) }
        }
        for path in checkouts {
            if let f = database.finding(id: "\(ctx.projectID.uuidString)|\(path)|\(raw)") { return f }
        }
        return nil
    }

    /// One finding: id, severity, fixed, source, title, plus only the flags
    /// that are set. `detail` adds dep_path, epss and first_seen.
    static func findingRow(_ f: Finding, summary: CVESummary?, detail: Bool = false) -> [String: Any] {
        var d: [String: Any] = ["id": findingRef(f), "source": f.source]
        if let cve = f.cveID, cve != f.vulnID { d["cve"] = cve }
        if let sev = summary?.severity { d["severity"] = sev.label.lowercased() }
        if summary?.isKEV == true {
            d["kev"] = true
            if let due = summary?.kevDueAt { d["kev_due"] = day(due) }
        }
        if let fixed = f.fixed {
            d["fixed"] = fixed
            if f.fixSource != .osv && f.fixSource != .ghsa { d["fix_source"] = f.fixSource.rawValue }
        } else if f.possible {
            d["possible"] = true
        } else {
            d["no_fix"] = true
        }
        if f.status != .open { d["status"] = f.status.rawValue }
        if f.direct { d["direct"] = true }
        if let title = summary?.title, !title.isEmpty { d["title"] = clip(title, titleLimit) }
        if let agent = f.agentSessionID { d["agent"] = agent.uuidString }
        if let pr = f.prURL { d["pr_url"] = pr }
        if let note = f.mitigation { d["mitigation"] = clip(note, noteLimit) }
        if let reason = f.ignoreReason { d["ignore_reason"] = clip(reason, noteLimit) }
        if let review = f.reviewAt { d["review_at"] = day(review) }
        if let closed = f.closedAt { d["closed_at"] = day(closed) }
        if detail {
            if let dep = f.depPath { d["dep_path"] = dep }
            if let epss = summary?.epss { d["epss"] = (epss * 1000).rounded() / 1000 }
            d["first_seen"] = day(f.firstSeenAt)
        }
        return d
    }

    /// "12 more not shown (3 high, 9 medium)".
    static func moreNote(_ hidden: [Finding], _ summaries: [String: CVESummary]) -> String {
        var bySeverity: [String: Int] = [:]
        for f in hidden { bySeverity[summaries[f.cveID ?? ""]?.severity?.label.lowercased() ?? "unscored", default: 0] += 1 }
        let order = ["critical", "high", "medium", "low", "none", "unscored"]
        let parts = bySeverity.sorted { (order.firstIndex(of: $0.key) ?? 9) < (order.firstIndex(of: $1.key) ?? 9) }.map { "\($0.value) \($0.key)" }
        return "\(hidden.count) more not shown (\(parts.joined(separator: ", "))); narrow with package, or raise limit"
    }

    // MARK: Records

    /// One CVE, compact: the facts an agent decides on, the affected
    /// entries as one line per range (`affectedLines`), three references.
    /// `package` keeps only the entries naming it.
    static func cveDict(_ s: CVESummary, affected: [AffectedPackage], package: String? = nil) -> [String: Any] {
        var d: [String: Any] = ["id": s.id, "kind": "cve", "title": s.title, "summary": clip(s.summary, summaryLimit)]
        if s.state != "PUBLISHED" { d["state"] = s.state }
        if let sev = s.severity { d["severity"] = sev.label.lowercased() }
        if let score = s.cvssScore { d["cvss_score"] = score }
        if s.isKEV {
            d["kev"] = true
            if let k = s.kevDueAt { d["kev_due"] = day(k) }
            if s.kevRansomware { d["kev_ransomware"] = true }
        }
        if let e = s.epss { d["epss"] = (e * 1000).rounded() / 1000 }
        if let e = s.ssvcExploitation, e != "none" { d["exploitation"] = e }
        if let p = s.publishedAt { d["published"] = day(p) }
        let lines = affectedLines(affected, package: package)
        d["affected"] = lines.lines
        if let hidden = lines.hiddenNote { d["affected_hidden"] = hidden }
        d["fixed_versions"] = lines.fixedVersions
        if let sol = s.solutions { d["solutions"] = clip(sol, noteLimit * 2) }
        if let w = s.workarounds { d["workarounds"] = clip(w, noteLimit * 2) }
        d["references"] = Array(s.references.prefix(referenceLimit))
        return d
    }

    /// `ghsa npm/brace-expansion: >=2.0.0 <2.1.3`, one line per distinct
    /// entry, the ecosystems' own ranges first. ADP vendor-product rows
    /// (Red Hat's dozens of images) are counted, not listed, unless
    /// `package` names one.
    static func affectedLines(_ affected: [AffectedPackage], package: String?) -> (lines: [String], fixedVersions: [String], hiddenNote: String?) {
        let wanted = package?.trimmingCharacters(in: .whitespaces).lowercased()
        let names: (AffectedPackage) -> [String] = { a in
            let viaPURL = a.purl.flatMap { PackageURL($0) }?.packageName
            return [a.package, a.product, viaPURL, a.package.map { Matcher.lastComponent($0) }].compactMap { $0?.lowercased() }
        }
        var shown: [AffectedPackage] = []
        var hidden = 0
        for a in affected {
            if let wanted, !wanted.isEmpty {
                if names(a).contains(wanted) { shown.append(a) } else { hidden += 1 }
            } else if a.source == .adp {
                hidden += 1
            } else {
                shown.append(a)
            }
        }
        let rank: [AffectedPackage.Source: Int] = [.osv: 0, .ghsa: 1, .vendor: 2, .cna: 3, .nvd: 4, .adp: 5]
        shown.sort { (rank[$0.source] ?? 9) < (rank[$1.source] ?? 9) }
        var seen = Set<String>()
        var lines: [String] = []
        for a in shown {
            let line = affectedLine(a)
            if seen.insert(line).inserted { lines.append(line) }
        }
        let fixed = Array(Set(shown.flatMap(\.fixedVersions))).sorted()
        var note: String?
        if hidden > 0 {
            note = (wanted ?? "").isEmpty
                ? "\(hidden) vendor product entries (adp) left out; pass package to see the ones naming it"
                : "\(hidden) entries for other packages left out"
        }
        return (lines, fixed, note)
    }

    static func affectedLine(_ a: AffectedPackage) -> String {
        var who: String
        if let p = a.package {
            who = a.ecosystem.map { "\($0.rawValue)/\(p)" } ?? p
        } else {
            who = [a.vendor, a.product].compactMap { $0 }.joined(separator: " ") + " (product)"
        }
        var what = a.ranges.map(rangeText)
        if !a.versions.isEmpty { what.append("= " + a.versions.prefix(5).joined(separator: ", ") + (a.versions.count > 5 ? ", …" : "")) }
        if what.isEmpty { what = a.fixedVersions.isEmpty ? ["no range"] : ["fixed " + a.fixedVersions.joined(separator: ", ")] }
        who = "\(a.source.rawValue) \(who)"
        return "\(who): \(what.joined(separator: "; "))"
    }

    /// `introduced 2.0.0, fixed 2.1.3` → `>=2.0.0 <2.1.3`; `introduced 0,
    /// fixed 1.1.17` → `<1.1.17`; several pairs joined with `; `.
    static func rangeText(_ r: VersionRangeSpec) -> String {
        var parts: [String] = []
        var current: String?
        for e in r.events {
            switch e {
            case .introduced(let v):
                if let c = current { parts.append(c.isEmpty ? "all" : c) }
                current = v == "0" ? "" : ">=\(v)"
            case .fixed(let v), .limit(let v):
                parts.append(((current ?? "") + " <\(v)").trimmingCharacters(in: .whitespaces))
                current = nil
            case .lastAffected(let v):
                parts.append(((current ?? "") + " <=\(v)").trimmingCharacters(in: .whitespaces))
                current = nil
            }
        }
        if let c = current { parts.append(c.isEmpty ? "all" : c) }
        return parts.joined(separator: "; ") + (r.kind == .git ? " (git)" : "")
    }

    /// Where a fixed version for this record comes from, by the spec's
    /// precedence, without an installed version to pin it to.
    static func bestFixSource(_ affected: [AffectedPackage]) -> FixSource {
        let withFix = affected.filter { !$0.fixedVersions.isEmpty }
        if withFix.contains(where: { $0.source == .osv }) { return .osv }
        if withFix.contains(where: { $0.source == .ghsa }) { return .ghsa }
        if withFix.contains(where: { $0.source == .vendor }) { return .vendor }
        if !withFix.isEmpty { return .cnaRange }
        return .none
    }

    static func searchRow(_ s: CVESummary, affected: [AffectedPackage]) -> [String: Any] {
        let named = affected.filter { $0.source != .adp }
        var d: [String: Any] = [
            "id": s.id,
            "title": clip(s.title.isEmpty ? s.summary : s.title, titleLimit),
            "packages": Array(Array(Set(named.compactMap { a in a.package.map { "\($0)\(a.ecosystem.map { " (\($0.rawValue))" } ?? "")" } ?? a.product })).sorted().prefix(8)),
            "fixed_versions": Array(Array(Set(named.flatMap(\.fixedVersions))).sorted().prefix(8)),
        ]
        if s.isKEV { d["kev"] = true }
        if let sev = s.severity { d["severity"] = sev.label.lowercased() }
        if let score = s.cvssScore { d["cvss_score"] = score }
        if let p = s.publishedAt { d["published"] = day(p) }
        return d
    }

    // MARK: Field reports

    /// The cached report as cve_get shows it: its summary and fix versions.
    static func fieldReportBrief(_ r: FieldReport) -> [String: Any] {
        var d: [String: Any] = ["untrusted": true, "created": day(r.createdAt)]
        if let s = r.structured {
            d["summary"] = clip(s.summary, noteLimit * 2)
            if !s.fix.versions.isEmpty { d["fix_versions"] = s.fix.versions }
        } else {
            d["summary"] = clip(r.text, noteLimit * 2)
        }
        return d
    }

    /// The structured part of a report plus its provenance (cve_field_report);
    /// the full text only travels in `framed`.
    static func fieldReportSummaryDict(_ r: FieldReport) -> [String: Any] {
        var d: [String: Any] = [
            "cve_id": r.cveID,
            "created_at": iso(r.createdAt),
            "effort": r.effort,
            "x_posts": r.xPostCount,
            "untrusted": true,
        ]
        if let cost = r.costUSD { d["cost_usd"] = cost }
        if let session = r.grokSessionID { d["grok_session_id"] = session }
        if let s = r.structured {
            d["summary"] = s.summary
            d["fix"] = ["versions": s.fix.versions, "links": s.fix.links, "confirmed_by": s.fix.confirmedBy.rawValue] as [String: Any]
            d["mitigations"] = s.mitigations
            d["exploitation"] = ["poc": s.exploitation.poc, "in_the_wild": s.exploitation.inTheWild.rawValue] as [String: Any]
            d["disputes"] = s.disputes.map { dispute -> [String: Any] in
                var e: [String: Any] = ["claim": dispute.claim]
                if let src = dispute.source { e["source"] = src }
                return e
            }
        } else {
            d["summary"] = String(r.text.prefix(300))
        }
        return d
    }

    // MARK: Text

    static func clip(_ s: String, _ limit: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count <= limit ? t : String(t.prefix(limit - 1)) + "…"
    }

    /// `2026-10-30`.
    static func day(_ date: Date) -> String { String(iso(date).prefix(10)) }
}
