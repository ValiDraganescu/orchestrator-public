import Combine
import XCTest
@testable import OrchestratorCore

/// Tests for the in-memory `RootProject.currentBranch` cache (PRD_26 /
/// TASK_1). Mirrors `RootProjectLocalBranchesTests` shape, with one
/// extra integration test against a real on-disk git repo so we cover
/// the detached-HEAD `nil` round-trip the branch-bar relies on.
final class RootProjectCurrentBranchTests: XCTestCase {

    /// `applyCurrentBranch(_:)` is the main-actor publish hook that
    /// `refreshCurrentBranch` calls back into. Asserts the cache reflects
    /// the supplied value AND `objectWillChange` fires so SwiftUI
    /// subscribers (the branch-bar) re-render.
    @MainActor
    func testApplyCurrentBranchPublishes() {
        let project = RootProject(cwd: "/tmp/proj")
        let exp = expectation(description: "objectWillChange fired")
        var cancellables = Set<AnyCancellable>()
        project.objectWillChange
            .sink { _ in exp.fulfill() }
            .store(in: &cancellables)

        project.applyCurrentBranch("main")

        wait(for: [exp], timeout: 1.0)
        XCTAssertEqual(project.currentBranch, "main")
    }

    /// Second apply with an identical value must NOT re-publish (mirrors
    /// the `applyLocalBranches` no-op-when-unchanged contract — avoids
    /// whipping `@Published` listeners through identical snapshots).
    @MainActor
    func testApplyCurrentBranchIdempotentForIdenticalValue() {
        let project = RootProject(cwd: "/tmp/proj")
        project.applyCurrentBranch("main")

        var fireCount = 0
        var cancellables = Set<AnyCancellable>()
        project.objectWillChange
            .sink { _ in fireCount += 1 }
            .store(in: &cancellables)

        project.applyCurrentBranch("main")

        XCTAssertEqual(fireCount, 0, "Identical value must not re-publish")
        XCTAssertEqual(project.currentBranch, "main")
    }

    /// `nil` is a meaningful state (detached HEAD) — applying it after
    /// a non-nil value must publish. And applying `nil` twice must NOT
    /// re-publish.
    @MainActor
    func testApplyCurrentBranchPublishesNilTransition() {
        let project = RootProject(cwd: "/tmp/proj")
        project.applyCurrentBranch("main")

        let exp = expectation(description: "objectWillChange fired on nil transition")
        var cancellables = Set<AnyCancellable>()
        project.objectWillChange
            .sink { _ in exp.fulfill() }
            .store(in: &cancellables)

        project.applyCurrentBranch(nil)

        wait(for: [exp], timeout: 1.0)
        XCTAssertNil(project.currentBranch)
    }

    /// Integration: real repo, three transitions — initial branch,
    /// checkout to a second branch, detach HEAD. The AC for this task
    /// calls for exactly this round-trip.
    @MainActor
    func testRefreshCurrentBranchAgainstRealRepo() async throws {
        let repo = try makeTempGitRepo()
        defer { try? FileManager.default.removeItem(at: repo) }

        let project = RootProject(cwd: repo.path)

        // On branch `main` after `makeTempGitRepo()`.
        try await refreshAndWait(project)
        XCTAssertEqual(project.currentBranch, "main")

        // Checkout a second branch outside the app.
        try runGit(["checkout", "-q", "-b", "feature/b"], in: repo)
        try await refreshAndWait(project)
        XCTAssertEqual(project.currentBranch, "feature/b")

        // Detach HEAD by checking out the commit SHA directly.
        let sha = try runGit(["rev-parse", "HEAD"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(["checkout", "-q", "--detach", sha], in: repo)
        try await refreshAndWait(project)
        XCTAssertNil(project.currentBranch)
    }

    // MARK: - Helpers

    /// Trigger `refreshCurrentBranch` and wait for the detached task's
    /// `MainActor.run` hop to publish. `objectWillChange.first()` would
    /// fire the very next runloop turn whether or not the publish
    /// happened, so instead we poll the published value with a short
    /// timeout. The probe + hop normally settle in <50ms.
    @MainActor
    private func refreshAndWait(_ project: RootProject) async throws {
        let before = project.currentBranch
        let beforeChecked = readChecked(project)
        project.refreshCurrentBranch()
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000) // 20ms
            // Either the value changed, or this is the first probe (in
            // which case the `currentBranchChecked` flip is what we wait
            // on — value may legitimately stay nil under detached HEAD).
            if project.currentBranch != before { return }
            if !beforeChecked, readChecked(project) { return }
        }
        XCTFail("refreshCurrentBranch did not publish within 5s")
    }

    /// Reads the private `currentBranchChecked` flag via Mirror. The
    /// alternative — exposing the flag — would leak an internal detail
    /// only the test cares about.
    @MainActor
    private func readChecked(_ project: RootProject) -> Bool {
        let mirror = Mirror(reflecting: project)
        for child in mirror.children where child.label == "currentBranchChecked" {
            if let v = child.value as? Bool { return v }
        }
        return false
    }

    private func makeTempGitRepo() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-currentbranch-gitrepo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try runGit(["init", "-q", "-b", "main"], in: base)
        try runGit(["config", "user.email", "test@orchestrator.local"], in: base)
        try runGit(["config", "user.name", "Orchestrator Tests"], in: base)
        try runGit(["config", "commit.gpgsign", "false"], in: base)
        let seed = base.appendingPathComponent("README.md")
        try "seed\n".write(to: seed, atomically: true, encoding: .utf8)
        try runGit(["add", "README.md"], in: base)
        try runGit(["commit", "-q", "-m", "seed"], in: base)
        return base
    }

    @discardableResult
    private func runGit(_ args: [String], in repo: URL) throws -> String {
        let p = Process()
        p.launchPath = "/usr/bin/env"
        p.arguments = ["git"] + args
        p.currentDirectoryURL = repo
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "RootProjectCurrentBranchTests.git",
                          code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(stderr)"])
        }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
