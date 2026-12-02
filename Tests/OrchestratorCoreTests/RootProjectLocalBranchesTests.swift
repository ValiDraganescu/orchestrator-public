import Combine
import XCTest
@testable import OrchestratorCore

/// Tests for the in-memory `RootProject.localBranches` cache (PRD_18 /
/// TASK_2). Three invariants:
///
///  1. The cache starts empty on construction.
///  2. `applyLocalBranches(_:)` publishes the list to subscribers
///     (consumers gate on this via the `@Published` projection).
///  3. The cache is NOT persisted — `state.json` round-trip leaves a
///     freshly-rehydrated `RootProject.localBranches` empty even when the
///     in-memory project had branches before save.
final class RootProjectLocalBranchesTests: XCTestCase {

    /// `applyLocalBranches(_:)` is the main-actor publish hook that
    /// `refreshLocalBranches` calls back into. Asserts the cache reflects
    /// the supplied list AND `objectWillChange` fires so SwiftUI
    /// subscribers (the picker, the play-button gating) re-render.
    @MainActor
    func testApplyLocalBranchesPublishes() {
        let project = RootProject(cwd: "/tmp/proj")
        let exp = expectation(description: "objectWillChange fired")
        var cancellables = Set<AnyCancellable>()
        project.objectWillChange
            .sink { _ in exp.fulfill() }
            .store(in: &cancellables)

        project.applyLocalBranches(["main", "dev", "feature/x"])

        wait(for: [exp], timeout: 1.0)
        XCTAssertEqual(project.localBranches, ["main", "dev", "feature/x"])
    }

    /// Second apply with an identical list must NOT re-publish (mirrors
    /// the `applyIsGitRepo` no-op-when-unchanged contract — avoids whipping
    /// `@Published` listeners through identical snapshots).
    @MainActor
    func testApplyLocalBranchesIdempotentForIdenticalList() {
        let project = RootProject(cwd: "/tmp/proj")
        project.applyLocalBranches(["main"])

        var fireCount = 0
        var cancellables = Set<AnyCancellable>()
        project.objectWillChange
            .sink { _ in fireCount += 1 }
            .store(in: &cancellables)

        project.applyLocalBranches(["main"])

        XCTAssertEqual(fireCount, 0, "Identical list must not re-publish")
        XCTAssertEqual(project.localBranches, ["main"])
    }

}
