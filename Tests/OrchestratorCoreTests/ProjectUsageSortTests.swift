import XCTest
@testable import OrchestratorCore

/// Pure-function tests for the **By Usage** sort projection and the
/// usage-count increment decision (PRD_28 / TASK_2).
///
/// No mocks, no AppKit — `orderedProjects` and `shouldCountProjectSwitch`
/// are pure derivations over plain values.
@MainActor
final class ProjectUsageSortTests: XCTestCase {
    /// Build a root with a known `usageCount` / `lastSelectedAt`. `cwd`
    /// doubles as a readable identity label in assertions.
    private func root(
        _ name: String,
        usageCount: Int = 0,
        lastSelectedAt: Date? = nil
    ) -> RootProject {
        RootProject(cwd: "/tmp/\(name)", usageCount: usageCount, lastSelectedAt: lastSelectedAt)
    }

    // MARK: - Usage ordering

    func testUsageOrdersByCountDescending() {
        let low = root("low", usageCount: 1)
        let high = root("high", usageCount: 9)
        let mid = root("mid", usageCount: 5)
        let ordered = orderedProjects([low, high, mid], sortMode: .usage)
        XCTAssertEqual(ordered.map(\.id), [high.id, mid.id, low.id])
    }

    func testUsageTieBreaksByLastSelectedAtDescending() {
        let older = root("older", usageCount: 3, lastSelectedAt: Date(timeIntervalSince1970: 1_000))
        let newer = root("newer", usageCount: 3, lastSelectedAt: Date(timeIntervalSince1970: 2_000))
        // Same count → the more recently selected project comes first.
        let ordered = orderedProjects([older, newer], sortMode: .usage)
        XCTAssertEqual(ordered.map(\.id), [newer.id, older.id])
    }

    func testUsageNoUsageProjectsSortLast() {
        let used = root("used", usageCount: 2, lastSelectedAt: Date(timeIntervalSince1970: 500))
        let neverA = root("neverA")
        let neverB = root("neverB")
        // No-usage projects (count 0, nil date) sort after any used one.
        let ordered = orderedProjects([neverA, used, neverB], sortMode: .usage)
        XCTAssertEqual(ordered.first?.id, used.id)
        XCTAssertEqual(Set(ordered.dropFirst().map(\.id)), [neverA.id, neverB.id])
    }

    func testUsageFullyTiedPreservesInsertionOrder() {
        // Equal count AND equal (nil) date → deterministic: insertion order.
        let first = root("first")
        let second = root("second")
        let third = root("third")
        let ordered = orderedProjects([first, second, third], sortMode: .usage)
        XCTAssertEqual(ordered.map(\.id), [first.id, second.id, third.id])
    }

    func testUsageEmptyRootsYieldsEmpty() {
        XCTAssertTrue(orderedProjects([], sortMode: .usage).isEmpty)
    }

    // MARK: - Usage-increment decision

    func testSwitchToDifferentProjectCounts() {
        let a = UUID(), b = UUID()
        XCTAssertTrue(shouldCountProjectSwitch(
            priorSelection: a, newSelection: b, isPostAddRoot: false
        ))
    }

    func testReselectingSameProjectDoesNotCount() {
        let a = UUID()
        XCTAssertFalse(shouldCountProjectSwitch(
            priorSelection: a, newSelection: a, isPostAddRoot: false
        ))
    }

    func testPostAddRootAutoSelectDoesNotCount() {
        // The auto-select that follows `addRoot` carries a brand-new id
        // (prior is something else, or nil) but must still not count.
        let prior = UUID(), fresh = UUID()
        XCTAssertFalse(shouldCountProjectSwitch(
            priorSelection: prior, newSelection: fresh, isPostAddRoot: true
        ))
        XCTAssertFalse(shouldCountProjectSwitch(
            priorSelection: nil, newSelection: fresh, isPostAddRoot: true
        ))
    }

    func testFirstSelectionFromNilCounts() {
        // Selecting a project when nothing was selected (e.g. first
        // deliberate pick after launch) is a genuine switch.
        let b = UUID()
        XCTAssertTrue(shouldCountProjectSwitch(
            priorSelection: nil, newSelection: b, isPostAddRoot: false
        ))
    }

    func testSelectingNothingNeverCounts() {
        let a = UUID()
        XCTAssertFalse(shouldCountProjectSwitch(
            priorSelection: a, newSelection: nil, isPostAddRoot: false
        ))
    }

    // MARK: - ProjectSortMode decode / fallback
    //
    // The persisted `projectSortMode` is a raw string; the decode rule
    // `ProjectSortMode.decoded(from:)` is the single call site used by
    // `TerminalStore.load()` / `reload()` to rehydrate it. The PRD and
    // the field doc promise that an unknown / garbage value falls back
    // to `.usage` — these tests pin that promise.

    func testDecodedFallsBackToUsageForNil() {
        // An older `state.json` has no `projectSortMode` key → nil.
        XCTAssertEqual(ProjectSortMode.decoded(from: nil), .usage)
    }

    func testDecodedFallsBackToUsageForGarbageString() {
        // A value from a future build or a hand-edited file.
        XCTAssertEqual(ProjectSortMode.decoded(from: "frecency"), .usage)
        XCTAssertEqual(ProjectSortMode.decoded(from: ""), .usage)
        XCTAssertEqual(ProjectSortMode.decoded(from: "Usage"), .usage) // case-sensitive
    }

    func testDecodedHonoursEveryKnownRawValue() {
        XCTAssertEqual(ProjectSortMode.decoded(from: "usage"), .usage)
        XCTAssertEqual(ProjectSortMode.decoded(from: "dateAdded"), .dateAdded)
        XCTAssertEqual(ProjectSortMode.decoded(from: "manual"), .manual)
    }

}
