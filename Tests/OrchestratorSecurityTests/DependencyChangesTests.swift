import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorSecurity

/// `cve_check_changes`: a branch's dependency changes read from two git
/// refs (a real repository in a temp folder, real `git`), and the report a
/// PR reviewer gets: what each new version carries, what each upgrade
/// resolves. The live OSV hook is a fake that answers with the real
/// GHSA-c76h-2ccp-4975 (undici < 6.21.1).
@MainActor
final class DependencyChangesTests: XCTestCase {
    private var db: SecurityDatabase!
    private var repo = ""
    private var liveCalls: [[InventoryItem]] = []

    override func setUp() async throws {
        db = try makeDatabase()
        repo = InventoryFixtures.temporaryDirectory(self)
    }

    // MARK: diff

    private func item(_ name: String, _ version: String, direct: Bool = false, eco: Ecosystem = .npm) -> InventoryItem {
        InventoryItem(scope: .thisMac, source: "pnpm-lock.yaml", ecosystem: eco, name: name, version: version, direct: direct)
    }

    func testDiffNamesEachVersionTheHeadBringsIn() {
        let base = [item("undici", "6.19.8", direct: true), item("ws", "8.18.0"), item("debug", "4.3.4"), item("ms", "2.1.2"),
                    item("ms", "2.1.3"), item("left-pad", "1.3.0")]
        let head = [item("undici", "6.21.1", direct: true), item("ws", "8.17.1"), item("debug", "4.3.4"), item("ms", "2.1.3"),
                    item("nanoid", "5.1.6", direct: true)]
        let changes = DependencyChanges.diff(base: base, head: head)
        func change(_ name: String) -> DependencyChange? { changes.first { $0.name == name } }
        XCTAssertEqual(change("undici")?.kind, .upgraded)
        XCTAssertEqual(change("undici")?.from, "6.19.8")
        XCTAssertEqual(change("undici")?.to, "6.21.1")
        XCTAssertEqual(change("ws")?.kind, .downgraded)
        XCTAssertEqual(change("nanoid")?.kind, .added)
        XCTAssertNil(change("nanoid")?.from)
        XCTAssertEqual(change("left-pad")?.kind, .removed)
        XCTAssertNil(change("left-pad")?.to)
        XCTAssertNil(change("debug"), "unchanged")
        XCTAssertNil(change("ms"), "dropping one of two versions brings nothing in")
        XCTAssertEqual(changes.prefix(2).map(\.name), ["nanoid", "undici"], "direct dependencies first")
    }

    func testOnlyTheFilesAScanWouldReadAreRead() {
        let paths = ["pnpm-lock.yaml", "web/package.json", "web/pnpm-lock.yaml", "node_modules/x/package-lock.json",
                     "Tests/Fixtures/inventory/docker/compose.yaml", "a/b/c/d/e/f/go.mod", "src/main.swift", "Dockerfile"]
        XCTAssertEqual(DependencyChanges.trackedPaths(paths), ["Dockerfile", "pnpm-lock.yaml", "web/pnpm-lock.yaml"], "manifests are read beside their lockfile, not on their own")
    }

    // MARK: git

    private func git(_ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " "))")
    }

    private func write(_ path: String, _ text: String) throws {
        let url = URL(fileURLWithPath: repo).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A pnpm v9 lockfile with these direct dependencies.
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

    /// base: undici 6.19.8 (vulnerable) + ws; head: undici 6.21.1 (fixed),
    /// a new direct `left-pad`, ws gone; a fixture lockfile and an
    /// uncommitted edit that must both be ignored.
    private func makeRepo() throws -> String {
        try git("init", "-q", "-b", "main")
        let base = [("undici", "6.19.8"), ("ws", "8.18.0")]
        try write("package.json", packageJSON(base))
        try write("pnpm-lock.yaml", pnpmLock(base))
        try git("add", ".")
        try git("commit", "-q", "-m", "base")
        try git("tag", "base")
        let head = [("left-pad", "1.3.0"), ("undici", "6.21.1")]
        try write("package.json", packageJSON(head))
        try write("pnpm-lock.yaml", pnpmLock(head))
        try write("Tests/Fixtures/pnpm-lock.yaml", pnpmLock([("lodash", "4.17.20")]))
        try git("add", ".")
        try git("commit", "-q", "-m", "head")
        // Never read: the worktree's own state.
        try write("pnpm-lock.yaml", pnpmLock([("evil", "6.6.6")]))
        return "base"
    }

    func testChangesBetweenTwoRefsComeFromGit() async throws {
        let base = try makeRepo()
        let set = try await DependencyChanges.between(repo: repo + "/", base: base, head: "HEAD")
        XCTAssertEqual(set.headFiles, ["pnpm-lock.yaml"], "the fixture lockfile is skipped")
        XCTAssertEqual(set.base.count, 40)
        let byName = Dictionary(set.changes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byName["undici"]?.kind, .upgraded)
        XCTAssertEqual(byName["undici"]?.direct, true)
        XCTAssertEqual(byName["left-pad"]?.kind, .added)
        XCTAssertEqual(byName["ws"]?.kind, .removed)
        XCTAssertNil(byName["evil"], "uncommitted edits are not the PR")
        XCTAssertNil(byName["lodash"])
        XCTAssertTrue(set.problems.isEmpty, "\(set.problems)")

        do {
            _ = try await DependencyChanges.between(repo: repo, base: "no-such-ref", head: "HEAD")
            XCTFail("an unknown ref is an error")
        } catch {
            XCTAssertTrue("\(error)".contains("not a commit"), "\(error)")
        }
    }

    /// The bundled video kit's `pnpm-lock.yaml` is ignored by its folder's
    /// `.gitignore` and only exists on disk: with HEAD = main it once read
    /// as 37 vulnerabilities the branch brought in.
    func testAWorkingTreeLeavesOutLockfilesGitIgnores() async throws {
        try git("init", "-q", "-b", "main")
        try write("package.json", packageJSON([("undici", "6.21.1")]))
        try write("pnpm-lock.yaml", pnpmLock([("undici", "6.21.1")]))
        try write("kit/.gitignore", "pnpm-lock.yaml\n")
        try write("kit/package.json", packageJSON([("basic-ftp", "5.3.1")]))
        try git("add", ".")
        try git("commit", "-q", "-m", "main")
        try write("kit/pnpm-lock.yaml", pnpmLock([("basic-ftp", "5.3.1")]))
        try write("web/pnpm-lock.yaml", pnpmLock([("left-pad", "1.3.0")]))

        let set = try await DependencyChanges.workingTree(checkout: repo, base: "HEAD")
        XCTAssertEqual(set.headFiles.sorted(), ["pnpm-lock.yaml", "web/pnpm-lock.yaml"])
        XCTAssertEqual(set.changes.map(\.name), ["left-pad"], "an untracked lockfile not ignored still counts")
    }

    // MARK: cve_check_changes

    private func handlers(cwd: String?) throws -> SecurityCommandHandlers {
        let vuln = try MatchingFixtures.vuln("GHSA-c76h-2ccp-4975")
        let hooks = SecurityHandlerHooks(
            callerCwd: { _ in cwd },
            checkPackagesLive: { items in
                await MainActor.run { self.liveCalls.append(items) }
                return items.map { $0.name == "undici" ? [vuln] : [] }
            })
        return SecurityControlHandlers.make(database: db, hooks: hooks)
    }

    private func run(_ args: [String: Any], cwd: String?) async throws -> [String: Any] {
        let out = try await handlers(cwd: cwd).checkChanges(Request(cmd: "cve_check_changes", args: args.mapValues(AnyCodable.init)),
                                                           CommandContext(projectID: UUID(), sessionID: UUID()))
        return try XCTUnwrap(out?.value as? [String: Any])
    }

    func testAnUpgradeThatFixesAVulnerabilityIsReportedAsResolving() async throws {
        let base = try makeRepo()
        let out = try await run(["base": base], cwd: repo)
        XCTAssertEqual(liveCalls.count, 1, "one batch")
        XCTAssertEqual(Set(liveCalls[0].map { "\($0.name)@\($0.version)" }), ["undici@6.21.1", "left-pad@1.3.0", "undici@6.19.8"],
                       "the new versions, then the replaced one")
        let changes = try XCTUnwrap(out["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0]["name"] as? String, "undici")
        XCTAssertEqual(changes[0]["change"] as? String, "upgraded")
        XCTAssertNil(changes[0]["vulnerabilities"], "6.21.1 is the fixed version")
        let resolves = try XCTUnwrap(changes[0]["resolves"] as? [[String: Any]])
        XCTAssertEqual(resolves.first?["cve_id"] as? String, "CVE-2025-22150")
        XCTAssertEqual(out["clean"] as? [String], ["npm left-pad 1.3.0 (new) (pnpm-lock.yaml, direct)"])
        XCTAssertEqual(out["removed"] as? [String], ["npm ws 8.18.0 (removed) (pnpm-lock.yaml, direct)"])
        XCTAssertEqual(out["live_osv"] as? Bool, true)
    }

    func testANewVulnerableVersionIsFlaggedWithItsFix() async throws {
        let base = try makeRepo()
        // The reverse: going from the fixed head back to the base brings 6.19.8 in.
        let out = try await run(["base": "HEAD", "head": base, "checkout": repo], cwd: nil)
        let changes = try XCTUnwrap(out["changes"] as? [[String: Any]])
        let undici = try XCTUnwrap(changes.first { $0["name"] as? String == "undici" })
        XCTAssertEqual(undici["change"] as? String, "downgraded")
        let vulns = try XCTUnwrap(undici["vulnerabilities"] as? [[String: Any]])
        XCTAssertEqual(vulns.first?["id"] as? String, "GHSA-c76h-2ccp-4975")
        XCTAssertEqual(vulns.first?["fixed"] as? String, "6.21.1")
        XCTAssertEqual(vulns.first?["severity"] as? String, "medium")
        let counts = try XCTUnwrap(out["counts"] as? [String: Int])
        XCTAssertEqual(counts["with_vulnerabilities"], 1)
        XCTAssertEqual(counts["removed"], 1)
    }

    func testBaseIsRequired() async throws {
        do {
            _ = try await run([:], cwd: repo)
            XCTFail("base is required")
        } catch {
            XCTAssertTrue("\(error)".contains("base required"), "\(error)")
        }
    }

    // MARK: live

    /// `CVE_LIVE=1 CVE_LIVE_CHANGES='<repo>|<base>|<head>'`: the real engine
    /// (live OSV) over a real repository's history.
    func testLiveCheckChanges() async throws {
        try XCTSkipUnless(InventoryFixtures.liveEnabled, "set CVE_LIVE=1")
        let spec = try XCTUnwrap(ProcessInfo.processInfo.environment["CVE_LIVE_CHANGES"], "CVE_LIVE_CHANGES='<repo>|<base>|<head>'")
            .split(separator: "|").map(String.init)
        let engine = SecurityEngine(SecurityEngine.Configuration(
            database: db, inventory: FakeInventory(), projects: PushedProjects(), alerts: FakeAlertSink()))
        let hooks = SecurityHandlerHooks(checkPackagesLive: { items in try await engine.checkPackagesLive(items) })
        let started = Date()
        let set = try await DependencyChanges.between(repo: spec[0], base: spec[1], head: spec[2])
        let out = await SecurityControlHandlers.report(set, database: db, hooks: hooks)
        let json = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        print("LIVE cve_check_changes in \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(out["verdict"] ?? "")")
        if let path = ProcessInfo.processInfo.environment["CVE_LIVE_OUT"] { try json.write(to: URL(fileURLWithPath: path)) }
        XCTAssertEqual(out["live_osv"] as? Bool, true)
    }
}

