import XCTest
@testable import OrchestratorCore

/// Pure-function tests for `defaultBranchReadiness(defaultBranch:localBranches:)`
/// — the three-state derivation that gates **Worktree dispatch** (PRD_18).
///
/// No I/O, no mocking: the function takes the configured branch and the
/// caller's `localBranches` cache and returns one of three cases.
final class DefaultBranchReadinessTests: XCTestCase {
    func testNilDefaultBranchIsUnset() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: nil, localBranches: ["main", "dev"]),
            .unset
        )
    }

    func testEmptyDefaultBranchIsUnset() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "", localBranches: ["main"]),
            .unset
        )
    }

    func testWhitespaceOnlyDefaultBranchIsUnset() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "   ", localBranches: ["main"]),
            .unset
        )
    }

    func testConfiguredBranchPresentInCacheIsReady() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "main", localBranches: ["main", "dev"]),
            .ready(branch: "main")
        )
    }

    func testConfiguredBranchAbsentFromCacheIsStale() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "missing", localBranches: ["main", "dev"]),
            .stale(branch: "missing")
        )
    }

    func testEmptyLocalBranchesCacheWithConfiguredBranchIsStale() {
        // The cache being empty (e.g. probe hasn't run yet, or repo has
        // no branches) is treated the same as the branch being missing —
        // we don't get a free pass for an empty cache. Callers that want
        // "don't gate until cache is populated" must track that separately.
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "main", localBranches: []),
            .stale(branch: "main")
        )
    }

    func testWhitespaceTrimmedBranchNameMatchesCache() {
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "  main  ", localBranches: ["main"]),
            .ready(branch: "main")
        )
    }

    func testBranchNameComparisonIsExact() {
        // Branch names are case-sensitive in git; the derivation respects
        // that. "Main" is not the same branch as "main".
        XCTAssertEqual(
            defaultBranchReadiness(defaultBranch: "Main", localBranches: ["main"]),
            .stale(branch: "Main")
        )
    }
}
