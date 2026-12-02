import Foundation

/// What `DocsCheckout.migrate` did.
public struct DocsMigration: Equatable, Sendable {
    /// The docs folder, now a worktree on `project-docs`.
    public var docs: URL
    public var defaultBranch: String
    /// The one commit on the default branch that removed the folder. Not pushed.
    public var removalCommit: String
    /// Untracked files that could not go into the docs folder (the docs
    /// branch has a file of the same name) are here; nil when all went in.
    /// Usually the legacy folder itself.
    public var leftAside: URL?
    /// Other local branches that still carry a copy under the legacy folder
    /// (`DocsCheckout.branchesTracking`). Harmless to the docs; merging the
    /// default branch into them removes the copy.
    public var branchesStillTracking: [String]
}

extension DocsCheckout {
    /// The top-level names that are docs. Anything else tracked under the
    /// folder stops the migration.
    static let migratedFolders: Set<String> = ["features", "knowledge", "issues", "app"]
    static let migratedFiles: Set<String> = ["project.md"]

    /// The supervisor skill's profile, copied in as `project.md` when the docs have none.
    static let supervisorProfile = ".claude/skills/supervisor/project.md"

    /// Moves the docs the default branch tracks under `legacyFolder` to
    /// `project-docs`, checked out at `folder`: `git subtree split` (history
    /// kept) → ONE commit on the default branch that removes `legacyFolder` →
    /// the branch → exclude entry → worktree at `folder`. Untracked files
    /// under the legacy folder move into the new one.
    ///
    /// Refuses, with the repository untouched, when the main checkout is not
    /// on the default branch, `project-docs` exists, any branch (local or
    /// remote) tracks files under `folder`, the legacy folder tracks files
    /// that aren't docs, or it has uncommitted changes. A failure before the
    /// removal commit puts the tree back as it was. Never pushes.
    @discardableResult
    public func migrate(mainCheckout: URL, legacyFolder: String = DocsSettings.legacyFolder,
                        folder: String = DocsSettings.defaultFolder,
                        defaultBranch: String? = nil) async throws -> DocsMigration {
        let legacy = try validated(legacyFolder)
        let folder = try validated(folder)
        let common = try await commonDirectory(of: mainCheckout)
        let branch: String
        if let defaultBranch { branch = defaultBranch } else { branch = await self.defaultBranch(mainCheckout: mainCheckout) }

        // Refusals: nothing has been touched yet.
        let current = await currentBranch(mainCheckout)
        guard current == branch else {
            throw DocsCheckoutError.notOnDefaultBranch(current: current, defaultBranch: branch)
        }
        if await refExists("refs/heads/\(ProjectDocs.branch)", in: mainCheckout) {
            throw DocsCheckoutError.branchExists(ProjectDocs.branch)
        }
        if await refExists("refs/remotes/origin/\(ProjectDocs.branch)", in: mainCheckout) {
            throw DocsCheckoutError.branchExists("origin/\(ProjectDocs.branch)")
        }
        let tracked = try await check("list the files under \(legacy)/",
                                      git.run(["ls-files", "-z", "--", legacy + "/"], in: mainCheckout)).nulSeparated
        guard !tracked.isEmpty else { throw DocsCheckoutError.nothingToMigrate(folder: legacy, branch: branch) }
        let unexpected = DocsCheckout.unexpectedFiles(tracked, folder: legacy)
        guard unexpected.isEmpty else { throw DocsCheckoutError.unexpectedFiles(unexpected) }
        let status = try await check("read the status of \(legacy)/", git.run(
            ["status", "--porcelain", "-z", "--untracked-files=no", "--", legacy + "/"], in: mainCheckout))
        let dirty = DocsCheckout.changedPaths(porcelainZ: status.stdout)
        guard dirty.isEmpty else { throw DocsCheckoutError.uncommittedChanges(dirty) }
        try await refuseTrackedFolder(folder, mainCheckout: mainCheckout)

        // The folder's history as its own commits. No branch yet: a failure
        // below leaves only unreachable objects behind.
        let split = try await check("split the history of \(legacy)/",
                                    git.run(["subtree", "split", "--prefix=\(legacy)"], in: mainCheckout, timeout: 1800))
        guard let docsTip = split.stdout.split(separator: "\n").last.map(String.init),
              docsTip.count >= 40, docsTip.allSatisfy(\.isHexDigit) else {
            throw DocsCheckoutError.gitFailed(step: "split the history of \(legacy)/", detail: split.detail)
        }

        // ONE commit on the default branch; only the folder's paths, so
        // whatever else the operator has staged stays staged.
        func restoreFolder() async {
            _ = await git.run(["reset", "-q", "HEAD", "--", legacy], in: mainCheckout)
            _ = await git.run(["checkout", "-q", "HEAD", "--", legacy], in: mainCheckout)
        }
        let removed = await git.run(["rm", "-r", "-q", "--", legacy], in: mainCheckout)
        guard removed.ok else {
            await restoreFolder()
            throw DocsCheckoutError.gitFailed(step: "remove \(legacy)/ from \(branch)", detail: removed.detail)
        }
        let committed = await git.run([
            "commit", "-q",
            "-m", DocsCheckout.removalSubject(legacyFolder: legacy),
            "-m", """
            The project's docs now live on the orphan branch `\(ProjectDocs.branch)` (history \
            kept, split from this branch), checked out as a git worktree at \(folder)/ in the \
            main checkout. Code branches and their worktrees no longer carry a copy.
            """,
            "--", legacy,
        ], in: mainCheckout, timeout: 600)
        guard committed.ok else {
            await restoreFolder()
            throw DocsCheckoutError.gitFailed(step: "commit the removal of \(legacy)/ on \(branch)", detail: committed.detail)
        }
        let removalCommit = try await check("read the removal commit", git.run(["rev-parse", "HEAD"], in: mainCheckout)).trimmed
        DocsMigratedMemo.set(true, mainCheckout)

        // From here the default branch has changed; what is left is what
        // `setUp` also does, and `setUp` finishes it if a step fails.
        let branched = await git.run(["branch", ProjectDocs.branch, docsTip], in: mainCheckout)
        guard branched.ok else {
            throw DocsCheckoutError.gitFailed(
                step: "create the \(ProjectDocs.branch) branch (the docs history is commit \(docsTip))", detail: branched.detail)
        }
        try DocsCheckout.addExclude(folder: folder, commonDirectory: common)
        var leftAside = try await attachWorktree(
            mainCheckout: mainCheckout, folder: folder, commonDirectory: common, createOrphan: false,
            profile: mainCheckout.appendingPathComponent(DocsCheckout.supervisorProfile))

        // What git left in the legacy folder is untracked (shots, notes): it
        // follows the docs. A file the docs branch also has stays where it is.
        let docs = mainCheckout.appendingPathComponent(folder, isDirectory: true)
        let legacyDirectory = mainCheckout.appendingPathComponent(legacy, isDirectory: true)
        if FileManager.default.fileExists(atPath: legacyDirectory.path) {
            DocsCheckout.merge(legacyDirectory, into: docs)
            if DocsCheckout.holdsFiles(legacyDirectory) {
                leftAside = leftAside ?? legacyDirectory
            } else {
                try? FileManager.default.removeItem(at: legacyDirectory)
            }
        }
        return DocsMigration(
            docs: docs, defaultBranch: branch, removalCommit: removalCommit, leftAside: leftAside,
            branchesStillTracking: await branchesTracking(folder: legacy, mainCheckout: mainCheckout))
    }

    /// Tracked paths that aren't docs, relative to the folder.
    static func unexpectedFiles(_ tracked: [String], folder: String) -> [String] {
        tracked.compactMap { path -> String? in
            guard path.hasPrefix(folder + "/") else { return path }
            let relative = String(path.dropFirst(folder.count + 1))
            let parts = relative.split(separator: "/", maxSplits: 1).map(String.init)
            guard let first = parts.first else { return nil }
            if parts.count == 1 { return migratedFiles.contains(first) ? nil : relative }
            return migratedFolders.contains(first) ? nil : relative
        }
    }

    /// The paths of a `git status --porcelain -z` listing, untracked and
    /// ignored entries left out. A rename's second field (its old path) is skipped.
    static func changedPaths(porcelainZ: String) -> [String] {
        var paths: [String] = []
        var fields = porcelainZ.split(separator: "\0", omittingEmptySubsequences: true).map(String.init).makeIterator()
        while let entry = fields.next() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            if code.contains("R") || code.contains("C") { _ = fields.next() }
            if code == "??" || code == "!!" { continue }
            paths.append(String(entry.dropFirst(3)))
        }
        return paths
    }
}
