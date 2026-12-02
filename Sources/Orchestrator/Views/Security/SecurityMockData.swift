import Foundation
import OrchestratorCore
import OrchestratorSecurity

/// Fake CVE Watch data for the `#Preview`s (never used by the app). Mirrors
/// the approved mockups: undici KEV, x/net, next, swift-nio, a Caddy
/// watchlist hit, sharp with no fix.
enum SecurityMockData {
    static let ringshadowID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    static let bridgeID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    static let agentID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    static let now = Date()
    static func minutes(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
    static func hours(_ h: Double) -> Date { minutes(h * 60) }

    static let undici = CVESummary(
        id: "CVE-2026-10421", assigner: "GitHub_M", publishedAt: hours(6.2), updatedAt: hours(2),
        title: "undici: request smuggling via chunked trailers",
        summary: "A crafted chunked response lets an attacker inject a second request on a kept-alive connection. Fixed in 6.21.3 and 7.4.1.",
        cvssScore: 9.8, cvssVector: "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H", severity: .critical,
        ssvcExploitation: "active", ssvcAutomatable: "yes",
        kevAddedAt: hours(0.5), kevDueAt: now.addingTimeInterval(20 * 86_400), epss: 0.62, epssPercentile: 0.98,
        references: ["https://www.cve.org/CVERecord?id=CVE-2026-10421", "https://github.com/advisories/GHSA-7x2m-xxxx-yyyy",
                     "https://github.com/nodejs/undici/commit/abc123", "https://nvd.nist.gov/vuln/detail/CVE-2026-10421"],
        seenAt: hours(6.1))
    static let next = CVESummary(id: "CVE-2026-10301", publishedAt: hours(3), title: "next: middleware auth bypass on rewrites",
                                 summary: "Rewrites skip middleware under some matchers.", cvssScore: 7.5, severity: .high, seenAt: hours(3))
    static let crypto = CVESummary(id: "CVE-2026-09812", publishedAt: hours(8), title: "golang.org/x/crypto: ssh key confusion",
                                   summary: "Key type confusion in the ssh package.", cvssScore: 6.1, severity: .medium)
    static let sharp = CVESummary(id: "CVE-2026-11402", publishedAt: hours(5), title: "sharp (libvips): heap overflow in TIFF decode",
                                  summary: "A crafted TIFF overflows a heap buffer in libvips.", cvssScore: 8.6, severity: .high, seenAt: hours(5))

    static let checkout = "/Users/me/git/ringshadow"

    static func finding(vuln: String, cve: String?, eco: Ecosystem, pkg: String, installed: String, fixed: String?,
                        source: String, dep: String? = nil, direct: Bool = false, status: FindingStatus = .open,
                        agent: UUID? = nil, firstSeen: Date = hours(3)) -> Finding {
        Finding(scope: .checkout(projectID: ringshadowID, checkoutPath: checkout), vulnID: vuln, cveID: cve, ecosystem: eco,
                package: pkg, installed: installed, source: source, depPath: dep, direct: direct, fixed: fixed,
                fixSource: fixed == nil ? .none : .osv, status: status, agentSessionID: agent, firstSeenAt: firstSeen)
    }

    static let undiciMain = finding(vuln: "GHSA-7x2m", cve: undici.id, eco: .npm, pkg: "undici", installed: "6.19.8",
                                    fixed: "6.21.3", source: "pnpm-lock.yaml", dep: "next › undici", status: .fixing, agent: agentID)
    static let nextMain = finding(vuln: "GHSA-next", cve: next.id, eco: .npm, pkg: "next", installed: "15.4.2",
                                  fixed: "15.4.7", source: "package.json", direct: true)
    static let cryptoMain = finding(vuln: "GO-2026-1234", cve: crypto.id, eco: .go, pkg: "golang.org/x/crypto", installed: "0.36.0",
                                    fixed: "0.39.0", source: "worker/go.sum")
    static let sharpMain = finding(vuln: sharp.id, cve: sharp.id, eco: .npm, pkg: "sharp", installed: "0.33.5", fixed: nil,
                                   source: "pnpm-lock.yaml", direct: true)

    static let fieldReport = FieldReport(
        cveID: undici.id, createdAt: minutes(38), costUSD: 0.23, durationMS: 42_000, xPostCount: 6,
        structured: FieldReport.Structured(
            summary: "Maintainer-confirmed fix in 6.21.3 and 7.4.1; two researchers say 7.4.1 still smuggles with a CRLF in trailer names.",
            fix: FieldReport.Fix(versions: ["6.21.3", "7.4.1"], links: ["https://github.com/nodejs/undici/releases/tag/v6.21.3"], confirmedBy: .maintainer),
            mitigations: ["Disable keep-alive on the outbound Agent until upgraded."],
            exploitation: FieldReport.Exploitation(poc: true, inTheWild: .reported),
            disputes: [FieldReport.Dispute(claim: "7.4.1 may be incomplete: CRLF in trailer names still smuggles", source: "https://x.com/researcher/status/1")],
            xPosts: ["https://x.com/nodejs/status/1", "https://x.com/researcher/status/1"]),
        text: "**Summary.** Maintainer-confirmed fix in 6.21.3 and 7.4.1.\n\n**Fix.** Release notes by the undici team: https://github.com/nodejs/undici/releases/tag/v6.21.3\n\n**Disputed.** Two researchers on X say 7.4.1 still smuggles with a CRLF in trailer names; no maintainer reply yet.\n\n**Mitigation.** Disable keep-alive on the outbound Agent.\n\n**Exploitation.** Public PoC; scanning reported by two vendors.")

    static let undiciDetail = SecurityDetailModel(
        cve: undici,
        hits: [
            SecurityCheckoutHit(id: undiciMain.id, projectID: ringshadowID, projectName: "ringshadow", checkoutLabel: "main",
                                whereLine: "pnpm-lock.yaml · undici 6.19.8 → 6.21.3", depLine: "via next › undici (transitive)",
                                status: .fixing, agentSessionID: agentID, noFix: false, possible: false),
            SecurityCheckoutHit(id: "bridge|undici", projectID: bridgeID, projectName: "bridge-server", checkoutLabel: "main",
                                whereLine: "web/pnpm-lock.yaml · undici 7.2.0 → 7.4.1", depLine: "direct dependency",
                                status: .open, noFix: false, possible: false),
        ],
        fieldReport: .ready(fieldReport),
        timeline: [
            SecurityTimelineEvent(id: "cna", at: hours(6.2), text: "CNA published · GitHub_M"),
            SecurityTimelineEvent(id: "seen", at: hours(6.1), text: "Seen in CVE List"),
            SecurityTimelineEvent(id: "adp", at: hours(4.7), text: "CISA ADP (SSVC) · exploitation active, automatable yes"),
            SecurityTimelineEvent(id: "kev", at: hours(0.5), text: "Added to KEV · due 2026-11-11"),
            SecurityTimelineEvent(id: "fr", at: minutes(38), text: "Field report · $0.23"),
            SecurityTimelineEvent(id: "nvd", at: nil, text: "NVD: Awaiting Enrichment"),
        ],
        references: SecurityLinks.safe(undici.references),
        affectedLines: ["npm · undici · fixed in 6.21.3, 7.4.1 (OSV)"])

    static let rows: [SecurityListRow] = [
        SecurityListRow(id: undici.id, severity: .critical, cvssScore: 9.8, isKEV: true, title: undici.title,
                        packageLine: "undici 6.19.8 → 6.21.3 · undici 7.2.0 → 7.4.1", projects: ["ringshadow", "bridge-server"], date: minutes(6), fixing: true),
        SecurityListRow(id: "CVE-2026-10388", severity: .high, cvssScore: 8.1, isKEV: false, title: "golang.org/x/net: HTTP/2 CONTINUATION flood",
                        packageLine: "golang.org/x/net 0.37.0 → 0.38.0", projects: ["bridge-server"], date: minutes(48)),
        SecurityListRow(id: next.id, severity: .high, cvssScore: 7.5, isKEV: false, title: next.title,
                        packageLine: "next 15.4.2 → 15.4.7", projects: ["ringshadow"], date: hours(3)),
        SecurityListRow(id: "CVE-2026-09977", severity: .medium, cvssScore: 5.3, isKEV: false, title: "swift-nio: unbounded header buffering",
                        packageLine: "swift-nio 2.80.0 → 2.81.0", projects: ["orchestrator"], date: hours(30)),
        SecurityListRow(id: "CVE-2026-10455", severity: nil, cvssScore: nil, isKEV: false, title: "Caddy: path traversal in file_server browse",
                        packageLine: "Watchlist · Caddy · CNA has not scored it yet", projects: ["this Mac"], date: minutes(2), possible: true),
    ]

    static let syncChips: [SecuritySyncChip] = [
        SecuritySyncChip(source: .cveList, lastOKAt: minutes(2)),
        SecuritySyncChip(source: .kev, lastOKAt: minutes(41)),
        SecuritySyncChip(source: .nvd, lastOKAt: minutes(72)),
        SecuritySyncChip(source: .osv, lastOKAt: minutes(9)),
        SecuritySyncChip(source: .epss, lastOKAt: hours(5)),
        SecuritySyncChip(source: .thisMac, lastOKAt: hours(1), error: "docker: daemon not running"),
    ]

    static let ringshadowSummary = SecuritySummary(open: 4, worstSeverity: .critical, kev: 1, noFix: 1, fixing: 1, ignored: 2)

    static let projectItem = ProjectSecurityModel(
        checkoutLabel: "origin/main @ 3f2a1c9", scannedAt: minutes(4), scanReason: "after pnpm-lock.yaml changed",
        openCount: 4, criticalCount: 1, kevCount: 1, noFixCount: 1, dependencyCount: 1284, directCount: 41,
        oldestOpenAt: hours(3), oldestOpenPackage: "next 15.4.2", ignoredCount: 2, nextReviewAt: now.addingTimeInterval(30 * 86_400),
        findings: [
            ProjectFindingRow(finding: undiciMain, cve: undici, resolvedIn: ["feat/billing"], fieldReport: .ready(fieldReport)),
            ProjectFindingRow(finding: nextMain, cve: next),
            ProjectFindingRow(finding: cryptoMain, cve: crypto),
            ProjectFindingRow(finding: sharpMain, cve: sharp, fixRecheckedAt: hours(2), fieldReport: .none(reason: nil)),
        ],
        dependencies: [
            ProjectDependencyRow(item: InventoryItem(scope: undiciMain.scope, source: "pnpm-lock.yaml", ecosystem: .npm, name: "next", version: "15.4.2", direct: true), openFindings: 1),
            ProjectDependencyRow(item: InventoryItem(scope: undiciMain.scope, source: "pnpm-lock.yaml", ecosystem: .npm, name: "undici", version: "6.19.8", depPath: "next › undici"), openFindings: 1),
            ProjectDependencyRow(item: InventoryItem(scope: undiciMain.scope, source: "worker/go.sum", ecosystem: .go, name: "golang.org/x/crypto", version: "0.36.0"), openFindings: 1),
            ProjectDependencyRow(item: InventoryItem(scope: undiciMain.scope, source: "ios/Package.resolved", ecosystem: .swiftURL, name: "swift-nio", version: "2.81.0", direct: true)),
        ],
        lockfiles: [
            ScannedLockfile(path: "pnpm-lock.yaml", ecosystem: .npm, packageCount: 1102),
            ScannedLockfile(path: "worker/go.sum", ecosystem: .go, packageCount: 164),
            ScannedLockfile(path: "ios/Package.resolved", ecosystem: .swiftURL, packageCount: 18),
        ],
        branches: [
            BranchDeltaRow(delta: CheckoutDelta(projectID: undiciMain.scope.projectID!, checkoutPath: "/wt/feat-billing", branch: "feat/billing",
                                                mainRef: "origin/main", resolves: [undiciMain.id], checkedAt: minutes(2)),
                           label: "feat/billing", isMainCheckout: false, introduced: []),
        ])
}
