import Foundation

/// What one checkout (a worktree, or the main checkout on a branch) does to
/// the project's dependencies against the main branch: the versions it
/// brings in that have known vulnerabilities, and the main branch's
/// findings its upgrades resolve. In memory only (recomputed on every
/// lockfile change and every main sync); the main branch's report is the
/// only one stored.
public struct CheckoutDelta: Sendable, Equatable, Identifiable {
    public var projectID: UUID
    public var checkoutPath: String
    /// The checkout's branch (nil when detached).
    public var branch: String?
    /// `origin/main`.
    public var mainRef: String
    /// Where the checkout forked from main (`git merge-base`).
    public var base: String?
    public var changes: [DependencyChange]
    /// One per vulnerability × package version the checkout brings in that
    /// main doesn't have; scoped `.checkout(projectID, checkoutPath)`,
    /// status `open`, never stored.
    public var introduced: [Finding]
    /// Main's live findings these changes resolve (their ids).
    public var resolves: [String]
    public var checkedAt: Date
    public var problems: [String]
    /// Why the delta could not be computed.
    public var error: String?

    public var id: String { checkoutPath }

    public init(projectID: UUID, checkoutPath: String, branch: String?, mainRef: String, base: String? = nil,
                changes: [DependencyChange] = [], introduced: [Finding] = [], resolves: [String] = [],
                checkedAt: Date = Date(), problems: [String] = [], error: String? = nil) {
        self.projectID = projectID
        self.checkoutPath = checkoutPath
        self.branch = branch
        self.mainRef = mainRef
        self.base = base
        self.changes = changes
        self.introduced = introduced
        self.resolves = resolves
        self.checkedAt = checkedAt
        self.problems = problems
        self.error = error
    }

    /// Nothing to show: no dependency change, nothing introduced or resolved.
    public var isQuiet: Bool { introduced.isEmpty && resolves.isEmpty && error == nil }

    /// The key a finding is compared by across recomputations.
    static func key(_ f: Finding) -> String {
        "\(f.cveID ?? f.vulnID)|\(f.ecosystem.rawValue)|\(f.package.lowercased())|\(f.installed)"
    }
}

/// What a Rescan did, for the toast: which commit, what it read, what
/// changed, how the branches look.
public struct RescanSummary: Sendable, Equatable {
    /// `origin/main`; nil when the report is the main checkout's disk.
    public var ref: String?
    public var shortSHA: String?
    /// The fetch moved the branch since the last scan.
    public var commitChanged: Bool
    public var fetchError: String?
    public var packages: Int
    public var lockfiles: Int
    public var newFindings: Int
    public var closedFindings: Int
    public var open: Int
    public var branchesChecked: Int
    /// Vulnerabilities the checkouts bring in, across all of them.
    public var introduced: Int

    public init(ref: String?, shortSHA: String?, commitChanged: Bool, fetchError: String?, packages: Int, lockfiles: Int,
                newFindings: Int, closedFindings: Int, open: Int, branchesChecked: Int, introduced: Int) {
        self.ref = ref
        self.shortSHA = shortSHA
        self.commitChanged = commitChanged
        self.fetchError = fetchError
        self.packages = packages
        self.lockfiles = lockfiles
        self.newFindings = newFindings
        self.closedFindings = closedFindings
        self.open = open
        self.branchesChecked = branchesChecked
        self.introduced = introduced
    }

    /// "origin/main @ 3f2a1c9 · 412 packages in 9 lockfiles · no new findings · 2 fixed".
    public var text: String {
        var parts: [String] = []
        if let ref {
            parts.append(shortSHA.map { "\(ref) @ \($0)" } ?? ref)
        } else {
            parts.append("main checkout")
        }
        parts.append("\(packages) package\(packages == 1 ? "" : "s") in \(lockfiles) file\(lockfiles == 1 ? "" : "s")")
        if newFindings == 0 && closedFindings == 0 {
            parts.append(open == 0 ? "nothing open" : "no change, \(open) open")
        } else {
            if newFindings > 0 { parts.append("\(newFindings) new") }
            if closedFindings > 0 { parts.append("\(closedFindings) fixed") }
            parts.append("\(open) open")
        }
        if branchesChecked > 0 {
            parts.append(introduced == 0 ? "\(branchesChecked) branch\(branchesChecked == 1 ? "" : "es") clean"
                : "branches bring in \(introduced)")
        }
        if let fetchError { parts.append("fetch failed: \(fetchError)") }
        return parts.joined(separator: " · ")
    }
}
