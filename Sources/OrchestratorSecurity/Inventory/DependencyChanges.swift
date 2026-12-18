import Foundation

/// One package whose version a branch changes: added, moved, or removed.
public struct DependencyChange: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case added, upgraded, downgraded, changed, removed
    }

    public var ecosystem: Ecosystem
    public var name: String
    /// The version at the base (nil when added). With several versions of
    /// the package at the base, the one the head dropped (else the highest).
    public var from: String?
    /// The version at the head (nil when removed).
    public var to: String?
    public var kind: Kind
    /// The lockfile (or Dockerfile / compose file) it is in, at the head
    /// (the base's for a removal).
    public var source: String
    public var direct: Bool
    public var depPath: String?

    public init(ecosystem: Ecosystem, name: String, from: String?, to: String?, kind: Kind, source: String,
                direct: Bool, depPath: String?) {
        self.ecosystem = ecosystem
        self.name = name
        self.from = from
        self.to = to
        self.kind = kind
        self.source = source
        self.direct = direct
        self.depPath = depPath
    }
}

/// What `DependencyChanges.between` read and found.
public struct DependencyChangeSet: Sendable {
    public var repo: String
    public var base: String
    public var head: String
    public var changes: [DependencyChange]
    /// Lockfiles, Dockerfiles and compose files parsed at each side.
    public var baseFiles: [String]
    public var headFiles: [String]
    /// Files that would not parse, per side (`head: pnpm-lock.yaml`).
    public var problems: [InventoryProblem]
}

/// A branch's dependency changes: the inventory at two git refs (the same
/// files, skips and parsers as a scan, read with `git show` instead of the
/// disk, so the worktree's own state never matters), diffed per package.
public enum DependencyChanges {
    /// `head` against `base`, per `(ecosystem, name)`: every version the
    /// head has that the base doesn't is one change (added when the base
    /// had no version of the package, else upgraded / downgraded / changed
    /// against the base version it replaces); a package the head no longer
    /// has at all is `removed`. Direct dependencies first, then by name.
    public static func diff(base: [InventoryItem], head: [InventoryItem]) -> [DependencyChange] {
        func key(_ i: InventoryItem) -> String { "\(i.ecosystem.rawValue)|\(i.name)" }
        let baseBy = Dictionary(grouping: base, by: key)
        let headBy = Dictionary(grouping: head, by: key)
        var out: [DependencyChange] = []
        for (k, headItems) in headBy {
            let baseItems = baseBy[k] ?? []
            let scheme = headItems[0].ecosystem.versionScheme
            let baseVersions = Set(baseItems.map(\.version))
            let headVersions = Set(headItems.map(\.version))
            let dropped = baseVersions.subtracting(headVersions)
            let replaced = (dropped.isEmpty ? baseVersions : dropped).max { VersionCompare.isLess($0, $1, scheme: scheme) }
            for version in headVersions.subtracting(baseVersions).sorted(by: { VersionCompare.isLess($0, $1, scheme: scheme) }) {
                // The row that says the most: direct, then the shortest path.
                let rows = headItems.filter { $0.version == version }
                let row = rows.first(where: \.direct) ?? rows.min { ($0.depPath?.count ?? 0) < ($1.depPath?.count ?? 0) } ?? rows[0]
                let kind: DependencyChange.Kind
                if let replaced {
                    switch VersionCompare.compare(version, replaced, scheme: scheme) {
                    case .orderedDescending: kind = .upgraded
                    case .orderedAscending: kind = .downgraded
                    case .orderedSame: kind = .changed
                    }
                } else {
                    kind = .added
                }
                out.append(DependencyChange(ecosystem: row.ecosystem, name: row.name, from: replaced, to: version, kind: kind,
                                            source: row.source, direct: rows.contains(where: \.direct), depPath: row.depPath))
            }
        }
        for (k, baseItems) in baseBy where headBy[k] == nil {
            let row = baseItems.first(where: \.direct) ?? baseItems[0]
            let scheme = row.ecosystem.versionScheme
            let from = Set(baseItems.map(\.version)).max { VersionCompare.isLess($0, $1, scheme: scheme) }
            out.append(DependencyChange(ecosystem: row.ecosystem, name: row.name, from: from, to: nil, kind: .removed,
                                        source: row.source, direct: baseItems.contains(where: \.direct), depPath: row.depPath))
        }
        return out.sorted { a, b in
            if a.direct != b.direct { return a.direct }
            if a.ecosystem != b.ecosystem { return a.ecosystem.rawValue < b.ecosystem.rawValue }
            if a.name != b.name { return a.name < b.name }
            return (a.to ?? "") < (b.to ?? "")
        }
    }

    /// Reads both refs of the repository `repo` (any path inside it) and
    /// diffs them. Throws when git is missing or a ref doesn't resolve.
    public static func between(repo: String, base: String, head: String, runner: ToolRunner = ToolRunner()) async throws -> DependencyChangeSet {
        guard let git = runner.locate("git") else { throw LockfileParseError("git is not installed") }
        let top = try await output(runner, git, ["-C", repo, "rev-parse", "--show-toplevel"], "git-toplevel")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func commit(_ ref: String) async throws -> String {
            do {
                return try await output(runner, git, ["-C", top, "rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}"], "git-rev-parse")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                throw LockfileParseError("'\(ref)' is not a commit in \(top) (fetch it first?)")
            }
        }
        let baseSHA = try await commit(base)
        let headSHA = try await commit(head)
        let scope = InventoryScope.checkout(projectID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, checkoutPath: top)
        let (baseScan, baseFiles) = try await scan(runner, git, top, baseSHA, scope)
        let (headScan, headFiles) = try await scan(runner, git, top, headSHA, scope)
        let problems = baseScan.problems.map { InventoryProblem(source: "base: \($0.source)", message: $0.message) }
            + headScan.problems.map { InventoryProblem(source: "head: \($0.source)", message: $0.message) }
        return DependencyChangeSet(repo: top, base: baseSHA, head: headSHA, changes: diff(base: baseScan.items, head: headScan.items),
                                   baseFiles: baseFiles, headFiles: headFiles, problems: problems)
    }

    /// A checkout's working tree (the disk, so an uncommitted `pnpm add`
    /// counts) against `base` (a commit, usually where the branch forked
    /// from main). `head` in the result is `"working tree"`. Lockfiles git
    /// ignores are left out: the base side only ever sees tracked files, so
    /// an ignored one (a bundled kit's local install) would read as every
    /// package in it brought in by the branch.
    public static func workingTree(checkout: String, base: String, runner: ToolRunner = ToolRunner()) async throws -> DependencyChangeSet {
        guard let git = runner.locate("git") else { throw LockfileParseError("git is not installed") }
        let top = try await output(runner, git, ["-C", checkout, "rev-parse", "--show-toplevel"], "git-toplevel")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseSHA: String
        do {
            baseSHA = try await output(runner, git, ["-C", top, "rev-parse", "--verify", "--end-of-options", "\(base)^{commit}"], "git-rev-parse")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw LockfileParseError("'\(base)' is not a commit in \(top) (fetch it first?)")
        }
        let scope = InventoryScope.checkout(projectID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, checkoutPath: top)
        let (baseScan, baseFiles) = try await scan(runner, git, top, baseSHA, scope)
        var headScan = await Task.detached(priority: .utility) { LockfileScanner.scanSync(root: top, scope: scope) }.value
        let ignored = await ignoredPaths(runner, git, top, headScan.files.map(\.path))
        if !ignored.isEmpty {
            headScan.items.removeAll { ignored.contains($0.source) }
            headScan.files.removeAll { ignored.contains($0.path) }
            headScan.problems.removeAll { ignored.contains($0.source) }
        }
        let problems = baseScan.problems.map { InventoryProblem(source: "base: \($0.source)", message: $0.message) }
            + headScan.problems.map { InventoryProblem(source: "working tree: \($0.source)", message: $0.message) }
        return DependencyChangeSet(repo: top, base: baseSHA, head: "working tree", changes: diff(base: baseScan.items, head: headScan.items),
                                   baseFiles: baseFiles, headFiles: headScan.files.map(\.path), problems: problems)
    }

    /// Which of `paths` (relative to `top`) git ignores. `check-ignore`
    /// exits 1 when none is, so its output is read whatever the status; a
    /// failure counts as nothing ignored. (`-z` needs `--stdin`, which
    /// `ToolRunner` has no way to feed: one path per line, unquoted.)
    static func ignoredPaths(_ runner: ToolRunner, _ git: String, _ top: String, _ paths: [String]) async -> Set<String> {
        guard !paths.isEmpty,
              let out = try? await runner.run(git, ["-C", top, "-c", "core.quotePath=false", "check-ignore", "--"] + paths, label: "git-check-ignore", timeout: 60, probe: true),
              !out.timedOut, out.status == 0 || out.status == 1
        else { return [] }
        return Set(out.text.split(separator: "\n").map(String.init))
    }

    /// The tracked files at `sha` the scanner would read (depth, skips),
    /// their text and their manifests' via `git show`, parsed.
    static func scan(_ runner: ToolRunner, _ git: String, _ top: String, _ sha: String, _ scope: InventoryScope) async throws -> (LockfileScanResult, [String]) {
        let listing = try await output(runner, git, ["-C", top, "ls-tree", "-r", "--name-only", "-z", sha], "git-ls-tree")
        let all = listing.split(separator: "\0").map(String.init)
        let present = Set(all)
        let tracked = trackedPaths(all)
        var wanted = Set(tracked)
        for path in tracked {
            guard let kind = LockfileKind.match(fileName: (path as NSString).lastPathComponent) else { continue }
            let dir = (path as NSString).deletingLastPathComponent
            for m in kind.manifestFileNames {
                let candidate = dir.isEmpty ? m : (dir as NSString).appendingPathComponent(m)
                if present.contains(candidate) { wanted.insert(candidate) }
            }
        }
        var texts: [String: String] = [:]
        for path in wanted.sorted() {
            let out = try await runner.run(git, ["-C", top, "show", "\(sha):\(path)"], label: "git-show", timeout: 60)
            if out.ok { texts[path] = out.text }
        }
        return (LockfileScanner.parse(paths: tracked, scope: scope) { texts[$0] }, tracked)
    }

    /// Paths the scanner would pick from a tree listing: a tracked file
    /// name, at most `LockfileScanner.maxDepth` directories down, no
    /// skipped directory (node_modules, fixtures, hidden, …) on the way.
    static func trackedPaths(_ paths: [String]) -> [String] {
        paths.filter { path in
            let components = path.split(separator: "/")
            guard let last = components.last, LockfileKind.match(fileName: String(last)) != nil else { return false }
            return components.count - 1 <= LockfileScanner.maxDepth && !InventorySkips.skips(relativePath: path)
        }.sorted()
    }

    private static func output(_ runner: ToolRunner, _ git: String, _ args: [String], _ label: String) async throws -> String {
        let out = try await runner.run(git, args, label: label, timeout: 60)
        guard out.ok else { throw LockfileParseError("git \(args.dropFirst(2).joined(separator: " ")) failed: \(out.logTail)") }
        return out.text
    }
}
