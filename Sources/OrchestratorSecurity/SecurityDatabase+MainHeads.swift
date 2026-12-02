import Foundation
import SQLite3

// `main_heads`: per project, the main branch its report is read from, the
// commit the last fetch saw and the commit the last scan read. A sync
// fetches, compares the two and rescans only when they differ.

/// One project's main branch as CVE Watch reads it (`MainBranch.resolve`).
public struct MainBranchHead: Hashable, Codable, Sendable {
    public var projectID: UUID
    /// The branch name: the project's pinned default branch, else the
    /// remote's HEAD, else `main` / `master`.
    public var branch: String
    /// The remote it is fetched from; nil when the repository has none (the
    /// local branch is read instead).
    public var remote: String?
    /// The commit the ref points at; nil when the checkout is not a git
    /// repository or the branch doesn't resolve (the disk is scanned).
    public var sha: String?
    /// The commit the last scan read.
    public var scannedSHA: String?
    public var fetchedAt: Date?
    public var scannedAt: Date?
    /// Why the last fetch or resolve failed (the report then stays on the
    /// last commit it read).
    public var error: String?

    public init(projectID: UUID, branch: String, remote: String? = nil, sha: String? = nil, scannedSHA: String? = nil,
                fetchedAt: Date? = nil, scannedAt: Date? = nil, error: String? = nil) {
        self.projectID = projectID
        self.branch = branch
        self.remote = remote
        self.sha = sha
        self.scannedSHA = scannedSHA
        self.fetchedAt = fetchedAt
        self.scannedAt = scannedAt
        self.error = error
    }

    /// `origin/main`, or `main` without a remote.
    public var ref: String { remote.map { "\($0)/\(branch)" } ?? branch }
    public var shortSHA: String? { sha.map { String($0.prefix(7)) } }
    /// The ref's commit has not been scanned yet.
    public var needsScan: Bool { sha != nil && sha != scannedSHA }
}

extension SecurityDatabase {
    public func mainHead(projectID: UUID) -> MainBranchHead? {
        query("SELECT project_id, branch, remote, sha, scanned_sha, fetched_at, scanned_at, error FROM main_heads WHERE project_id = ?1;",
              bind: { st in bindText(st, 1, projectID.uuidString) }) { st -> MainBranchHead? in
            guard let pid = readText(st, 0).flatMap(UUID.init(uuidString:)), let branch = readText(st, 1) else { return nil }
            return MainBranchHead(projectID: pid, branch: branch, remote: readText(st, 2), sha: readText(st, 3), scannedSHA: readText(st, 4),
                                  fetchedAt: readOptDate(st, 5), scannedAt: readOptDate(st, 6), error: readText(st, 7))
        }.first ?? nil
    }

    public func putMainHead(_ h: MainBranchHead) throws {
        try transaction {
            try exec("""
                INSERT OR REPLACE INTO main_heads (project_id, branch, ref, remote, sha, scanned_sha, fetched_at, scanned_at, error)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);
                """) { st in
                bindText(st, 1, h.projectID.uuidString)
                bindText(st, 2, h.branch)
                bindText(st, 3, h.ref)
                bindOptText(st, 4, h.remote)
                bindOptText(st, 5, h.sha)
                bindOptText(st, 6, h.scannedSHA)
                bindOptDate(st, 7, h.fetchedAt)
                bindOptDate(st, 8, h.scannedAt)
                bindOptText(st, 9, h.error)
            }
        }
    }

    public func deleteMainHead(projectID: UUID) throws {
        try transaction {
            try exec("DELETE FROM main_heads WHERE project_id = ?1;") { st in bindText(st, 1, projectID.uuidString) }
        }
    }
}
