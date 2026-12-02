import XCTest
@testable import OrchestratorCore

/// `Worktrees.syncBranchFromRemote` against real repos: a bare "remote",
/// the project clone, and a second clone that pushes new commits.
final class WorktreeBaseSyncTests: XCTestCase {
    private var root: URL!
    private var remote: String { root.appendingPathComponent("remote.git").path }
    private var project: String { root.appendingPathComponent("project").path }
    private var other: String { root.appendingPathComponent("other").path }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("base-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(["init", "--bare", "--initial-branch=main", remote], in: root.path)
        try git(["clone", remote, project], in: root.path)
        try commit("a.txt", "one", in: project)
        try git(["push", "-u", "origin", "main"], in: project)
        try git(["clone", remote, other], in: root.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func git(_ args: [String], in cwd: String) throws -> String {
        let r = Worktrees.runGit(args: ["-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, cwd: cwd)
        guard r.exit == 0 else { throw NSError(domain: "git", code: Int(r.exit), userInfo: [NSLocalizedDescriptionKey: "git \(args): \(r.stderr)"]) }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ file: String, _ text: String, in repo: String) throws {
        try text.write(toFile: (repo as NSString).appendingPathComponent(file), atomically: true, encoding: .utf8)
        try git(["add", file], in: repo)
        try git(["commit", "-m", "\(file) \(text)"], in: repo)
    }

    private func pushFromOther(_ file: String = "b.txt", _ text: String = "remote") throws {
        try git(["pull", "--ff-only"], in: other)
        try commit(file, text, in: other)
        try git(["push", "origin", "main"], in: other)
    }

    private func head(_ ref: String, in repo: String) throws -> String { try git(["rev-parse", ref], in: repo) }

    func testUpToDate() {
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"), .upToDate(remoteRef: "origin/main"))
    }

    func testNoRemote() throws {
        let lone = root.appendingPathComponent("lone").path
        try git(["init", "--initial-branch=main", lone], in: root.path)
        try commit("a.txt", "x", in: lone)
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: lone, branch: "main"), .noRemote)
    }

    func testBranchMissingOnRemote() throws {
        try git(["branch", "dev"], in: project)
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "dev"), .noRemote)
    }

    func testFastForwardsCheckedOutBranchInPlace() throws {
        try pushFromOther()
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"),
                       .fastForwarded(remoteRef: "origin/main", commits: 1))
        XCTAssertEqual(try head("main", in: project), try head("main", in: other))
        // The working tree moved with the ref.
        XCTAssertTrue(FileManager.default.fileExists(atPath: (project as NSString).appendingPathComponent("b.txt")))
    }

    func testFastForwardsBranchNotCheckedOut() throws {
        try git(["checkout", "-b", "feature"], in: project)
        try pushFromOther()
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"),
                       .fastForwarded(remoteRef: "origin/main", commits: 1))
        XCTAssertEqual(try head("main", in: project), try head("main", in: other))
        XCTAssertEqual(try git(["branch", "--show-current"], in: project), "feature")
    }

    func testUnrelatedLocalChangesDoNotBlock() throws {
        try "wip".write(toFile: (project as NSString).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try pushFromOther("b.txt")
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"),
                       .fastForwarded(remoteRef: "origin/main", commits: 1))
    }

    func testConflictingLocalChangesBlock() throws {
        let before = try head("main", in: project)
        try "wip".write(toFile: (project as NSString).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try pushFromOther("a.txt", "remote edit")
        guard case .blocked(let ref, let behind, let detail) = Worktrees.syncBranchFromRemote(repoPath: project, branch: "main") else {
            return XCTFail("expected blocked")
        }
        XCTAssertEqual(ref, "origin/main")
        XCTAssertEqual(behind, 1)
        XCTAssertTrue(detail.contains("overwritten"), detail)
        XCTAssertEqual(try head("main", in: project), before)
    }

    func testLocalAhead() throws {
        try commit("c.txt", "local", in: project)
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"),
                       .localAhead(remoteRef: "origin/main", commits: 1))
    }

    func testDivergedLeavesLocalAlone() throws {
        try commit("c.txt", "local", in: project)
        let before = try head("main", in: project)
        try pushFromOther()
        XCTAssertEqual(Worktrees.syncBranchFromRemote(repoPath: project, branch: "main"),
                       .diverged(remoteRef: "origin/main", ahead: 1, behind: 1))
        XCTAssertEqual(try head("main", in: project), before)
        XCTAssertFalse(BranchSync.diverged(remoteRef: "origin/main", ahead: 1, behind: 1).isCurrent)
    }

    func testUnreachableRemote() throws {
        try git(["remote", "set-url", "origin", root.appendingPathComponent("missing.git").path], in: project)
        guard case .fetchFailed(let remote, _) = Worktrees.syncBranchFromRemote(repoPath: project, branch: "main") else {
            return XCTFail("expected fetchFailed")
        }
        XCTAssertEqual(remote, "origin")
    }
}
