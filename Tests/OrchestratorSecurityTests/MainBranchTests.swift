import XCTest
@testable import OrchestratorSecurity

/// The git side of "the report is the main branch's", over real
/// repositories in a temp folder: an `origin` (bare), a clone whose main
/// checkout sits on a feature branch, and a linked worktree.
final class MainBranchTests: XCTestCase {
    private var root = ""
    private var origin = ""
    private var clone = ""
    private let projectID = UUID()

    override func setUpWithError() throws {
        root = InventoryFixtures.temporaryDirectory(self)
        origin = root + "/origin.git"
        clone = root + "/app"
    }

    @discardableResult
    private func git(_ dir: String, _ args: String...) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " ")) in \(dir)")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ dir: String, _ path: String, _ text: String) throws {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func pnpmLock(_ deps: [(String, String)]) -> String {
        var s = "lockfileVersion: '9.0'\n\nimporters:\n\n  .:\n    dependencies:\n"
        for (n, v) in deps { s += "      \(n):\n        specifier: ^\(v)\n        version: \(v)\n" }
        s += "\npackages:\n\n"
        for (n, v) in deps { s += "  \(n)@\(v):\n    resolution: {integrity: sha512-x}\n\n" }
        s += "snapshots:\n\n"
        for (n, v) in deps { s += "  \(n)@\(v): {}\n\n" }
        return s
    }

    private func packageJSON(_ deps: [(String, String)]) -> String {
        "{\"name\": \"app\", \"dependencies\": {" + deps.map { "\"\($0.0)\": \"^\($0.1)\"" }.joined(separator: ", ") + "}}\n"
    }

    private func commitDeps(_ dir: String, _ deps: [(String, String)], _ message: String) throws {
        try write(dir, "package.json", packageJSON(deps))
        try write(dir, "pnpm-lock.yaml", pnpmLock(deps))
        try git(dir, "add", ".")
        try git(dir, "commit", "-q", "-m", message)
    }

    /// origin/main with undici 6.19.8; a clone whose main checkout is on
    /// `feature` with a different lockfile on disk.
    private func makeRepos() throws {
        try FileManager.default.createDirectory(atPath: origin, withIntermediateDirectories: true)
        try git(origin, "init", "-q", "--bare", "-b", "main")
        let seed = root + "/seed"
        try FileManager.default.createDirectory(atPath: seed, withIntermediateDirectories: true)
        try git(seed, "init", "-q", "-b", "main")
        try commitDeps(seed, [("undici", "6.19.8")], "base")
        try git(seed, "remote", "add", "origin", origin)
        try git(seed, "push", "-q", "origin", "main")
        try git(root, "clone", "-q", origin, clone)
        try git(clone, "checkout", "-q", "-b", "feature")
        try commitDeps(clone, [("undici", "6.19.8"), ("lodash", "4.17.20")], "feature")
    }

    // MARK: resolve

    func testResolveFetchesTheRemoteBranchWithoutTouchingTheCheckout() async throws {
        try makeRepos()
        let first = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: "main", fetch: false)
        XCTAssertEqual(first.branch, "main")
        XCTAssertEqual(first.remote, "origin")
        XCTAssertEqual(first.ref, "origin/main")
        let base = try git(clone, "rev-parse", "origin/main")
        XCTAssertEqual(first.sha, base)
        XCTAssertNil(first.fetchedAt, "not asked to fetch")

        // Someone merges into main on the remote.
        let seed = root + "/seed"
        try commitDeps(seed, [("undici", "7.0.1")], "bump")
        try git(seed, "push", "-q", "origin", "main")
        let fetched = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: "main", fetch: true)
        XCTAssertEqual(fetched.sha, try git(seed, "rev-parse", "HEAD"))
        XCTAssertNotNil(fetched.fetchedAt)
        XCTAssertNil(fetched.error)
        XCTAssertEqual(try git(clone, "rev-parse", "--abbrev-ref", "HEAD"), "feature", "the checkout stays where it was")
    }

    func testResolveFallsBackToTheRemotesHeadThenTheLocalBranch() async throws {
        try makeRepos()
        let unpinned = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: nil, fetch: false)
        XCTAssertEqual(unpinned.branch, "main", "origin/HEAD")
        XCTAssertEqual(unpinned.ref, "origin/main")

        let local = root + "/local"
        try FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
        try git(local, "init", "-q", "-b", "main")
        try commitDeps(local, [("ws", "8.18.0")], "one")
        let noRemote = await MainBranch.resolve(projectID: projectID, repo: local, pinned: nil, fetch: true)
        XCTAssertNil(noRemote.remote)
        XCTAssertEqual(noRemote.ref, "main")
        XCTAssertEqual(noRemote.sha, try git(local, "rev-parse", "HEAD"))
        XCTAssertNil(noRemote.error)
    }

    func testANonGitFolderHasNoCommitAndAMissingBranchSaysSo() async throws {
        let plain = root + "/plain"
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        let none = await MainBranch.resolve(projectID: projectID, repo: plain, pinned: nil, fetch: true)
        XCTAssertNil(none.sha, "the main checkout's disk is the report")
        XCTAssertNil(none.error)

        try makeRepos()
        let missing = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: "release", fetch: false)
        XCTAssertNil(missing.sha)
        XCTAssertTrue(missing.error?.contains("branch release not found") ?? false, missing.error ?? "")
    }

    // MARK: Reading main

    func testTheInventoryIsReadAtTheCommitNotFromTheDisk() async throws {
        try makeRepos()
        try write(clone, "pnpm-lock.yaml", pnpmLock([("evil", "6.6.6")]))
        try write(clone, ".orchestrator/security-mitigations.json", "{\"mitigations\": []}")
        let seed = root + "/seed"
        let entry = Mitigation(vulnID: "CVE-2025-22150", ecosystem: "npm", package: "undici", version: "6.19.8", note: "guarded",
                               mitigatedAt: Date(timeIntervalSince1970: 1_790_000_000))
        try MitigationsFile.upsert(entry, checkoutPath: seed)
        try git(seed, "add", ".")
        try git(seed, "commit", "-q", "-m", "mitigate")
        try git(seed, "push", "-q", "origin", "main")
        let head = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: "main", fetch: true)
        let sha = try XCTUnwrap(head.sha)

        let provider = LiveInventoryProvider(readImages: false)
        let scan = await provider.scan(projectID: projectID, checkoutPath: clone, commit: sha)
        XCTAssertEqual(scan.items.map(\.name), ["undici"], "main's lockfile, not the feature checkout's disk")
        XCTAssertEqual(scan.items.first?.scope, .checkout(projectID: projectID, checkoutPath: clone))
        XCTAssertEqual(scan.sources.map(\.source), ["pnpm-lock.yaml"])
        XCTAssertEqual(scan.mitigations.map(\.note), ["guarded"], "main's mitigations file")
    }

    // MARK: Branch deltas

    func testAWorktreesUncommittedLockfileChangeIsItsDelta() async throws {
        try makeRepos()
        let head = await MainBranch.resolve(projectID: projectID, repo: clone, pinned: "main", fetch: false)
        let mainSHA = try XCTUnwrap(head.sha)
        let worktree = root + "/app-worktrees/wt"
        try git(clone, "worktree", "add", "-q", "-b", "wt", worktree, "origin/main")
        // `pnpm add left-pad`, not committed.
        try write(worktree, "pnpm-lock.yaml", pnpmLock([("left-pad", "1.3.0"), ("undici", "6.21.1")]))

        let provider = LiveInventoryProvider(readImages: false)
        let changes = try await provider.checkoutChanges(checkout: worktree, mainCommit: mainSHA)
        XCTAssertEqual(changes.branch, "wt")
        XCTAssertEqual(changes.set.base, mainSHA, "forked from main: the merge-base is main's commit")
        XCTAssertEqual(changes.set.head, "working tree")
        let byName = Dictionary(changes.set.changes.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["left-pad"]?.kind, .added)
        XCTAssertEqual(byName["undici"]?.kind, .upgraded)
        XCTAssertEqual(byName["undici"]?.from, "6.19.8")

        // The main checkout on `feature`: its committed lodash is its delta.
        let feature = try await provider.checkoutChanges(checkout: clone, mainCommit: mainSHA)
        XCTAssertEqual(feature.branch, "feature")
        XCTAssertEqual(feature.set.changes.map(\.name), ["lodash"])
    }
}
