import Foundation
import OrchestratorCore
import OrchestratorSecurity

/// Everything Project ▸ Library ▸ Security shows: the project's one
/// report (its main branch's) and every checkout's branch delta.
struct ProjectSecurityModel: Equatable, Sendable {
    /// "origin/main @ 3f2a1c9", or "main checkout" for a project without git.
    var checkoutLabel: String
    var scannedAt: Date?
    /// "after pnpm-lock.yaml changed" / "at launch" / "Rescan"; nil = unknown.
    var scanReason: String?

    var openCount = 0
    var criticalCount = 0
    var kevCount = 0
    var noFixCount = 0
    var dependencyCount = 0
    var directCount = 0
    var oldestOpenAt: Date?
    /// "next 15.4.2": the package of the oldest open finding.
    var oldestOpenPackage: String?
    var ignoredCount = 0
    /// Named in the checkout's mitigations file (not open, not closed).
    var mitigatedCount = 0
    /// The soonest ignore review date.
    var nextReviewAt: Date?

    var findings: [ProjectFindingRow] = []
    var dependencies: [ProjectDependencyRow] = []
    var lockfiles: [ScannedLockfile] = []
    /// Every checkout's delta against main, the main checkout first.
    var branches: [BranchDeltaRow] = []
    /// Lockfiles that didn't parse, for the footer note.
    var parseProblems: [String] = []
    /// Direct dependencies behind their newest stable release.
    var outdated: OutdatedReport = .empty
}

/// One finding in the project's table.
struct ProjectFindingRow: Identifiable, Equatable, Sendable {
    var finding: Finding
    /// nil when the vulnerability has no CVE yet (advisory only).
    var cve: CVESummary?
    /// Short advisory summary when `cve` is nil.
    var advisorySummary: String?
    /// Branches whose dependency changes resolve this finding, by name.
    var resolvedIn: [String] = []
    /// When "No fix published" was last re-checked against CNA, OSV, GHSA.
    var fixRecheckedAt: Date?
    var fieldReport: FieldReportState = .none(reason: nil)

    var id: String { finding.id }

    var severity: Severity? { cve?.severity }
    var isKEV: Bool { cve?.isKEV ?? false }
    var ordering: SeverityOrdering.Key {
        SeverityOrdering.Key(severity: severity, score: cve?.cvssScore, isKEV: isKEV,
                             date: cve?.publishedAt ?? finding.firstSeenAt, package: finding.package, id: id)
    }
    var vulnTitle: String {
        if let cve, !cve.title.isEmpty { return cve.title }
        return advisorySummary ?? finding.vulnID
    }
    /// "CVE-2026-10421 · request smuggling" — the id plus a short title.
    var cveLine: String {
        let id = finding.cveID ?? finding.vulnID
        let title = vulnTitle
        guard !title.isEmpty, title != id else { return id }
        return "\(id) · \(ProjectFindingRow.shortTitle(title, package: finding.package))"
    }

    /// "undici: request smuggling via chunked trailers" → "request smuggling via chunked trailers".
    static func shortTitle(_ title: String, package: String) -> String {
        let prefix = package + ":"
        if title.lowercased().hasPrefix(prefix.lowercased()) {
            return title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        }
        return title
    }
}

/// One installed package in the Dependencies view.
struct ProjectDependencyRow: Identifiable, Equatable, Sendable {
    var item: InventoryItem
    var openFindings = 0

    var id: String { "\(item.source)|\(item.ecosystem.rawValue)|\(item.name)|\(item.version)" }
}

/// One lockfile (or Dockerfile) the scan read.
struct ScannedLockfile: Identifiable, Equatable, Sendable {
    /// Relative to the checkout: "worker/go.sum".
    var path: String
    var ecosystem: Ecosystem
    var packageCount: Int

    var id: String { path }

    /// "npm" / "Go" / "SwiftPM" / "Docker".
    var ecosystemLabel: String {
        switch ecosystem {
        case .swiftURL: return "SwiftPM"
        case .dockerImage: return "Docker"
        default: return ecosystem.rawValue
        }
    }
}

/// One checkout's delta against the main branch: what its dependency
/// changes bring in (as finding rows, for the same pills and lines as the
/// main table) and how many of main's findings they resolve.
struct BranchDeltaRow: Identifiable, Equatable, Sendable {
    var delta: CheckoutDelta
    /// The branch ("feat/billing"), else the folder name.
    var label: String
    var isMainCheckout: Bool
    var introduced: [ProjectFindingRow]

    var id: String { delta.checkoutPath }
    var checkoutPath: String { delta.checkoutPath }
    var quiet: Bool { delta.isQuiet }
}

/// Findings | Outdated | Dependencies, kept in `ProjectWorkspaceUI`.
enum ProjectSecurityMode: String, CaseIterable, Sendable {
    case findings, outdated, dependencies
}
