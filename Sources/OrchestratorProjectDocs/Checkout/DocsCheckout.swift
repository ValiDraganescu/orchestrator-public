import Foundation

/// Where a project's docs are, and the git that puts them there: the orphan
/// branch `project-docs` checked out as a worktree at `<main checkout>/<folder>`.
///
/// Everything here runs git, so nothing here is called from a view body:
/// callers `await` it from a task and cache what they show. `setUp` and
/// `migrate` are operator-triggered. Nothing pushes, forces or deletes a branch.
public struct DocsCheckout: Sendable {
    public enum State: Equatable, Sendable {
        /// No docs worktree, and the default branch tracks no docs under the legacy folder.
        case notSetUp
        /// The default branch still tracks the docs under the legacy folder
        /// (`<legacy>/features/*/feature.md` or `<legacy>/knowledge/INDEX.md`): `migrate`.
        case legacyFolderOnMain
        /// The folder is a worktree of this repository on `project-docs`.
        case ready(URL)
    }

    public var git: DocsGit
    /// `git worktree add --orphan` needs git 2.42; off (or on its failure) the
    /// branch starts from an empty root commit made with plumbing instead.
    var usesOrphanFlag = true

    public init(git: DocsGit = DocsGit()) {
        self.git = git
    }

    // MARK: - State

    /// Two or three short git calls. `defaultBranch` is the project's default
    /// branch when the caller knows it; nil resolves it as `Worktrees.defaultBranch` does.
    public func state(mainCheckout: URL, folder: String = DocsSettings.defaultFolder,
                      legacyFolder: String = DocsSettings.legacyFolder,
                      defaultBranch: String? = nil) async -> State {
        guard let folder = DocsSettings.normalizedFolder(folder) else { return .notSetUp }
        let docs = mainCheckout.appendingPathComponent(folder, isDirectory: true)
        if await isDocsWorktree(docs, of: mainCheckout) { return .ready(docs) }
        let branch: String
        if let defaultBranch { branch = defaultBranch } else { branch = await self.defaultBranch(mainCheckout: mainCheckout) }
        guard let legacy = DocsSettings.normalizedFolder(legacyFolder) else { return .notSetUp }
        let listed = await git.run(["ls-tree", "-r", "--name-only", "-z", branch, "--",
                                    legacy + "/features/", legacy + "/knowledge/INDEX.md"], in: mainCheckout, probe: true)
        let isLegacy = listed.ok && listed.nulSeparated.contains { DocsCheckout.isDocsMarker($0, legacyFolder: legacy) }
        return isLegacy ? .legacyFolderOnMain : .notSetUp
    }

    /// `<legacy>/features/<feature>/feature.md` or `<legacy>/knowledge/INDEX.md`:
    /// what tells project docs from a `docs/` that holds other things.
    static func isDocsMarker(_ path: String, legacyFolder: String) -> Bool {
        guard path.hasPrefix(legacyFolder + "/") else { return false }
        let parts = path.dropFirst(legacyFolder.count + 1).split(separator: "/")
        if parts.count == 2 { return parts[0] == "knowledge" && parts[1] == "INDEX.md" }
        return parts.count == 3 && parts[0] == "features" && parts[2] == "feature.md"
    }

    /// The repository's default branch: `origin/HEAD`, else `main`, `master`,
    /// the current branch.
    public func defaultBranch(mainCheckout: URL) async -> String {
        let symref = await git.run(["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"], in: mainCheckout, probe: true)
        if symref.ok, let slash = symref.trimmed.firstIndex(of: "/") {
            let name = String(symref.trimmed[symref.trimmed.index(after: slash)...])
            if !name.isEmpty { return name }
        }
        for candidate in ["main", "master"] where await refExists("refs/heads/\(candidate)", in: mainCheckout) {
            return candidate
        }
        return await currentBranch(mainCheckout) ?? "main"
    }

    /// Branches (other than `project-docs`) that track files under `folder`:
    /// local ones, and with `remotes` the remote-tracking ones too (`origin/x`).
    /// Asked of the legacy folder it lists the branches that still carry an
    /// old copy of the docs (merging the default branch into them removes it);
    /// asked of the docs folder with `remotes`, any hit means a checkout could
    /// write over the docs, which is why `setUp` and `migrate` refuse then.
    public func branchesTracking(folder: String = DocsSettings.legacyFolder, mainCheckout: URL,
                                 remotes: Bool = false) async -> [String] {
        guard let folder = DocsSettings.normalizedFolder(folder) else { return [] }
        let refs = await git.run(["for-each-ref", "--format=%(refname) %(symref)"] + (remotes ? ["refs/heads", "refs/remotes"] : ["refs/heads"]),
                                 in: mainCheckout)
        var hits: [String] = []
        for line in refs.stdout.split(separator: "\n") {
            let fields = line.split(separator: " ")
            // `origin/HEAD` is a pointer to a branch listed anyway.
            guard fields.count == 1, let ref = fields.first.map(String.init) else { continue }
            let short: String
            if ref.hasPrefix("refs/heads/") {
                short = String(ref.dropFirst("refs/heads/".count))
                if short == ProjectDocs.branch { continue }
            } else {
                short = String(ref.dropFirst("refs/remotes/".count))
                if short.split(separator: "/", maxSplits: 1).last.map(String.init) == ProjectDocs.branch { continue }
            }
            let tracked = await git.run(["ls-tree", "--name-only", ref, "--", folder + "/"], in: mainCheckout, probe: true)
            if tracked.ok, !tracked.trimmed.isEmpty { hits.append(short) }
        }
        return hits
    }

    /// Throws when a code branch tracks files under the docs folder.
    func refuseTrackedFolder(_ folder: String, mainCheckout: URL) async throws {
        let holders = await branchesTracking(folder: folder, mainCheckout: mainCheckout, remotes: true)
        guard holders.isEmpty else { throw DocsCheckoutError.folderTrackedByBranches(folder: folder, branches: holders) }
    }

    // MARK: - Set up

    /// Sets the docs up for a project that has none: the orphan branch
    /// `project-docs` (the existing local one, else tracking `origin/project-docs`
    /// when that ref is there, else new), the folder in `info/exclude`, the
    /// worktree at `<main>/<folder>`, the seed files and their commit.
    /// Already `ready` returns the folder. Returns the docs folder.
    ///
    /// Refuses when the default branch tracks the docs under `legacyFolder`
    /// (migrate instead) and when any branch, local or remote, tracks files
    /// under `folder`: only a path no code branch has is safe to exclude.
    @discardableResult
    public func setUp(mainCheckout: URL, folder: String = DocsSettings.defaultFolder,
                      legacyFolder: String = DocsSettings.legacyFolder,
                      defaultBranch: String? = nil) async throws -> URL {
        let folder = try validated(folder)
        let common = try await commonDirectory(of: mainCheckout)
        let branch: String
        if let defaultBranch { branch = defaultBranch } else { branch = await self.defaultBranch(mainCheckout: mainCheckout) }
        switch await state(mainCheckout: mainCheckout, folder: folder, legacyFolder: legacyFolder, defaultBranch: branch) {
        case .ready(let docs): return docs
        case .legacyFolderOnMain:
            throw DocsCheckoutError.legacyFolder(folder: DocsSettings.normalizedFolder(legacyFolder) ?? legacyFolder, branch: branch)
        case .notSetUp: break
        }
        try await refuseTrackedFolder(folder, mainCheckout: mainCheckout)

        let docs = mainCheckout.appendingPathComponent(folder, isDirectory: true)
        var startsFromNothing = false
        if await !refExists("refs/heads/\(ProjectDocs.branch)", in: mainCheckout) {
            if await refExists("refs/remotes/origin/\(ProjectDocs.branch)", in: mainCheckout) {
                try await check("track origin/\(ProjectDocs.branch)", git.run(
                    ["branch", "--track", ProjectDocs.branch, "origin/\(ProjectDocs.branch)"], in: mainCheckout))
            } else {
                startsFromNothing = true
                // Files nobody tracks would become the first docs commit: the
                // operator moves them away (or in again) knowingly.
                if DocsCheckout.holdsFiles(docs) { throw DocsCheckoutError.folderNotEmpty(docs.path) }
            }
        }
        try DocsCheckout.addExclude(folder: folder, commonDirectory: common)
        _ = try await attachWorktree(mainCheckout: mainCheckout, folder: folder, commonDirectory: common,
                                     createOrphan: startsFromNothing)
        return docs
    }

    // MARK: - Shared steps (set up and migrate)

    /// Adds the worktree at `<main>/<folder>`, seeds it and commits the seed.
    /// Files already in the folder (untracked on every branch, e.g. `shots/`)
    /// are moved aside first and back after. Returns where anything that
    /// could not go back was left (a file the docs branch also has), else nil.
    /// `profile` is a file to seed `project.md` from when the docs have none.
    func attachWorktree(mainCheckout: URL, folder: String, commonDirectory: URL,
                        createOrphan: Bool, profile: URL? = nil) async throws -> URL? {
        let fm = FileManager.default
        let docs = mainCheckout.appendingPathComponent(folder, isDirectory: true)
        var aside: URL?
        if DocsCheckout.holdsFiles(docs) {
            let parked = commonDirectory.appendingPathComponent("orc-docs-aside-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do { try fm.moveItem(at: docs, to: parked) } catch {
                throw DocsCheckoutError.gitFailed(step: "move the untracked files in \(folder)/ aside", detail: error.localizedDescription)
            }
            aside = parked
        }
        func putBack() {
            guard let aside else { return }
            try? fm.removeItem(at: docs)   // an empty folder a failed add left
            try? fm.moveItem(at: aside, to: docs)
        }

        // A docs folder deleted by hand leaves a stale registration that blocks the add.
        _ = await git.run(["worktree", "prune"], in: mainCheckout)
        do {
            if createOrphan {
                try await addOrphanWorktree(docs, mainCheckout: mainCheckout)
            } else {
                try await check("add the \(ProjectDocs.branch) worktree at \(folder)/",
                                git.run(["worktree", "add", docs.path, ProjectDocs.branch], in: mainCheckout))
            }
        } catch {
            putBack()
            throw error
        }

        try DocsSeed.seed(docs, profile: profile)
        try await commitAll(in: docs, message: "docs: set up project docs")
        guard let aside else { return nil }
        DocsCheckout.merge(aside, into: docs)
        if DocsCheckout.holdsFiles(aside) { return aside }
        try? fm.removeItem(at: aside)
        return nil
    }

    private func addOrphanWorktree(_ docs: URL, mainCheckout: URL) async throws {
        if usesOrphanFlag {
            let added = await git.run(["worktree", "add", "--orphan", "-b", ProjectDocs.branch, docs.path], in: mainCheckout, probe: true)
            if added.ok { return }
            // Anything but "git too old for --orphan" left the branch or the folder behind.
            let branchThere = await refExists("refs/heads/\(ProjectDocs.branch)", in: mainCheckout)
            if branchThere || DocsCheckout.holdsFiles(docs) {
                throw DocsCheckoutError.gitFailed(step: "add the \(ProjectDocs.branch) worktree", detail: added.detail)
            }
        }
        // git before 2.42: an empty root commit, then an ordinary worktree.
        let tree = try await check("write the empty tree", git.run(["mktree"], in: mainCheckout)).trimmed
        let root = try await check("create the first \(ProjectDocs.branch) commit", git.run(
            ["commit-tree", tree, "-m", "docs: start project docs"], in: mainCheckout)).trimmed
        try await check("create the \(ProjectDocs.branch) branch",
                        git.run(["branch", ProjectDocs.branch, root], in: mainCheckout))
        try await check("add the \(ProjectDocs.branch) worktree",
                        git.run(["worktree", "add", docs.path, ProjectDocs.branch], in: mainCheckout))
    }

    /// `git add -A` + commit in the docs worktree; nothing staged is not an
    /// error. The repository's hooks are for code and are skipped here.
    func commitAll(in docs: URL, message: String) async throws {
        try await check("stage the docs", git.run(["add", "-A"], in: docs))
        let staged = await git.run(["diff", "--cached", "--quiet"], in: docs, probe: true)
        if staged.ok { return }
        try await check("commit the docs", git.run(["commit", "-q", "--no-verify", "-m", message], in: docs))
    }

    /// Appends `/<folder>/` to `<common git dir>/info/exclude` unless it is there.
    static func addExclude(folder: String, commonDirectory: URL) throws {
        let file = commonDirectory.appendingPathComponent("info/exclude")
        let pattern = "/\(folder)/"
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == pattern }) { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += "# Orchestrator: the project docs, a worktree of the \(ProjectDocs.branch) branch\n\(pattern)\n"
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            throw DocsCheckoutError.gitFailed(step: "add \(pattern) to info/exclude", detail: error.localizedDescription)
        }
    }

    // MARK: - Helpers

    func validated(_ folder: String) throws -> String {
        guard let clean = DocsSettings.normalizedFolder(folder) else { throw DocsCheckoutError.invalidFolder(folder) }
        return clean
    }

    /// The repository's shared git directory (`.git` of the main checkout).
    func commonDirectory(of checkout: URL) async throws -> URL {
        let result = await git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: checkout)
        guard result.ok, !result.trimmed.isEmpty else { throw DocsCheckoutError.notAGitRepository(checkout.path) }
        return URL(fileURLWithPath: result.trimmed, isDirectory: true)
    }

    func refExists(_ ref: String, in checkout: URL) async -> Bool {
        await git.run(["show-ref", "--verify", "--quiet", ref], in: checkout, probe: true).ok
    }

    /// The checked-out branch; nil on a detached HEAD.
    func currentBranch(_ checkout: URL) async -> String? {
        let head = await git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: checkout, probe: true)
        return head.ok && !head.trimmed.isEmpty ? head.trimmed : nil
    }

    @discardableResult
    func check(_ step: String, _ output: DocsGit.Output) throws -> DocsGit.Output {
        guard output.ok else { throw DocsCheckoutError.gitFailed(step: step, detail: output.detail) }
        return output
    }

    /// True when `docs` is a worktree of `mainCheckout`'s repository on `project-docs`.
    private func isDocsWorktree(_ docs: URL, of mainCheckout: URL) async -> Bool {
        // A linked worktree's `.git` is a file; skip git when it isn't there.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: docs.appendingPathComponent(".git").path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        async let inDocs = git.run(["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel",
                                    "--symbolic-full-name", "HEAD"], in: docs, probe: true)
        async let inMain = git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: mainCheckout, probe: true)
        let (docsResult, mainResult) = await (inDocs, inMain)
        let lines = docsResult.stdout.split(separator: "\n").map(String.init)
        guard docsResult.ok, mainResult.ok, lines.count == 3 else { return false }
        return DocsCheckout.samePath(lines[0], mainResult.trimmed)
            && DocsCheckout.samePath(lines[1], docs.path)
            && lines[2] == "refs/heads/\(ProjectDocs.branch)"
    }

    static func samePath(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL.path
            == URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// True when `folder` exists and has anything in it.
    static func holdsFiles(_ folder: URL) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return !entries.isEmpty
    }

    /// Moves everything under `source` to the same place under `target`,
    /// descending into folders both have. A file `target` already has stays in `source`.
    static func merge(_ source: URL, into target: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: source.path)) ?? [] {
            let from = source.appendingPathComponent(name)
            let to = target.appendingPathComponent(name)
            var fromIsDirectory: ObjCBool = false
            var toIsDirectory: ObjCBool = false
            _ = fm.fileExists(atPath: from.path, isDirectory: &fromIsDirectory)
            if !fm.fileExists(atPath: to.path, isDirectory: &toIsDirectory) {
                try? fm.moveItem(at: from, to: to)
            } else if fromIsDirectory.boolValue, toIsDirectory.boolValue {
                merge(from, into: to)
                if !holdsFiles(from) { try? fm.removeItem(at: from) }
            }
        }
    }
}
