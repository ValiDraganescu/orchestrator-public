import Foundation

// The value types `SecurityStore`'s query methods return to the views.
// Plain data, computed off main from the database; the views hold them
// in their own state and key reloads on the store's change counter.

/// One scope's (or project's) badge numbers: cheap to observe, no rows.
public struct SecuritySummary: Hashable, Codable, Sendable {
    public var open: Int
    public var worstSeverity: Severity?
    public var kev: Int
    public var noFix: Int
    public var possible: Int
    public var fixing: Int
    public var ignored: Int
    /// Named in the checkout's mitigations file; not counted as open.
    public var mitigated: Int

    public init(open: Int = 0, worstSeverity: Severity? = nil, kev: Int = 0, noFix: Int = 0, possible: Int = 0, fixing: Int = 0,
                ignored: Int = 0, mitigated: Int = 0) {
        self.open = open
        self.worstSeverity = worstSeverity
        self.kev = kev
        self.noFix = noFix
        self.possible = possible
        self.fixing = fixing
        self.ignored = ignored
        self.mitigated = mitigated
    }

    public static let empty = SecuritySummary()
    public var isEmpty: Bool { open == 0 && fixing == 0 }

    /// Over open + fixing findings; `severityOf` resolves a finding's CVE.
    public static func make(findings: [Finding], severityOf: (Finding) -> Severity?, isKEV: (Finding) -> Bool) -> SecuritySummary {
        var s = SecuritySummary()
        for f in findings {
            switch f.status {
            case .ignored: s.ignored += 1; continue
            case .mitigated: s.mitigated += 1; continue
            case .fixed: continue
            case .fixing: s.fixing += 1
            case .open: break
            }
            s.open += 1
            if let sev = severityOf(f), sev > (s.worstSeverity ?? .none) { s.worstSeverity = sev }
            if isKEV(f) { s.kev += 1 }
            if f.noFix { s.noFix += 1 }
            if f.possible { s.possible += 1 }
        }
        return s
    }
}

/// The Security tab's feed views (spec §9 sidebar).
public enum SecurityFeedView: String, CaseIterable, Codable, Sendable {
    case affectingProjects, kev, watchlist, recent24h, ignored

    public var label: String {
        switch self {
        case .affectingProjects: return "Affecting my projects"
        case .kev: return "KEV"
        case .watchlist: return "Watchlist matches"
        case .recent24h: return "All new · 24 h"
        case .ignored: return "Ignored"
        }
    }
}

/// One row of the feed list: the record plus what it hits.
public struct SecurityFeedRow: Hashable, Sendable, Identifiable {
    public var cve: CVESummary
    /// Projects with an open, fixing or mitigated finding on it.
    public var projectIDs: [UUID]
    /// `undici 6.19.8 → 6.21.1` style labels, one per distinct package.
    public var packages: [String]
    public var hitsThisMac: Bool

    public var id: String { cve.id }

    public init(cve: CVESummary, projectIDs: [UUID] = [], packages: [String] = [], hitsThisMac: Bool = false) {
        self.cve = cve
        self.projectIDs = projectIDs
        self.packages = packages
        self.hitsThisMac = hitsThisMac
    }
}

/// The detail pane: everything about one CVE.
public struct SecurityCVEDetail: Hashable, Sendable {
    public enum TimelineKind: String, Codable, Sendable, CaseIterable {
        case published, updated, seen, adp, kev, fieldReport, nvdChecked, epss
        public var label: String {
            switch self {
            case .published: return "CNA published"
            case .updated: return "Record updated"
            case .seen: return "Seen in CVE List"
            case .adp: return "CISA ADP (SSVC)"
            case .kev: return "Added to KEV"
            case .fieldReport: return "Field report"
            case .nvdChecked: return "NVD checked"
            case .epss: return "EPSS scored"
            }
        }
    }
    public struct TimelineEntry: Hashable, Sendable, Identifiable {
        public var kind: TimelineKind
        public var date: Date
        public var note: String?
        public var id: String { kind.rawValue }
        public init(kind: TimelineKind, date: Date, note: String? = nil) {
            self.kind = kind
            self.date = date
            self.note = note
        }
    }

    public var summary: CVESummary
    public var affected: [AffectedPackage]
    /// Findings across every project and This Mac, any status.
    public var findings: [Finding]
    public var fieldReport: FieldReport?
    /// Oldest first.
    public var timeline: [TimelineEntry]
    public var nvdCheckedAt: Date?

    public init(summary: CVESummary, affected: [AffectedPackage], findings: [Finding], fieldReport: FieldReport?, timeline: [TimelineEntry], nvdCheckedAt: Date?) {
        self.summary = summary
        self.affected = affected
        self.findings = findings
        self.fieldReport = fieldReport
        self.timeline = timeline
        self.nvdCheckedAt = nvdCheckedAt
    }
}

/// One scanned source (lockfile, Dockerfile, the Nix profile) of a scope.
public struct SecurityLockfile: Hashable, Sendable, Identifiable {
    public var source: String
    public var ecosystem: Ecosystem
    public var count: Int
    public var id: String { "\(source)|\(ecosystem.rawValue)" }
    public init(source: String, ecosystem: Ecosystem, count: Int) {
        self.source = source
        self.ecosystem = ecosystem
        self.count = count
    }
}
