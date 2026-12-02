import XCTest
@testable import OrchestratorShared

/// Tests for `AppSupportNamespace.isSafeNamespace` — the validation gate on
/// the `ORCHESTRATOR_APP_SUPPORT_NAMESPACE` test-seam env var. A malformed
/// or hostile value must be rejected so the override can only ever name a
/// direct child of `Application Support` (never escape via `/` or `..`).
///
/// The env-read side of `AppSupportNamespace.name` is process-global state
/// and is exercised end-to-end by every test that calls
/// `TestNamespaceIsolation.activate()`; this file pins the pure predicate.
final class AppSupportNamespaceTests: XCTestCase {

    /// This class never calls `TestNamespaceIsolation.activate()`: the
    /// load-time hook (`Tests/TestProcessIsolation`) must already have moved
    /// the process off the live tree, also when this test runs first or
    /// alone in its process.
    func testEveryTestProcessIsOffTheLiveNamespace() {
        XCTAssertTrue(AppSupportNamespace.name.hasPrefix("OrchestratorCoreTests"),
                      "a test process persists under \(AppSupportNamespace.name)")
    }

    func testAcceptsTheExpectedNamespaceLiterals() {
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("Orchestrator"))
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("OrchestratorTest"))
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("OrchestratorLab"))
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("OrchestratorCoreTests"),
                      "the namespace TestNamespaceIsolation actually uses must validate")
    }

    func testAcceptsSafeCharsetValues() {
        // Alphanumerics plus . _ - are the full permitted set.
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("Orchestrator_dev-2.0"))
        XCTAssertTrue(AppSupportNamespace.isSafeNamespace("abc123"))
    }

    func testRejectsEmptyAndDotComponents() {
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace(""),
                       "empty must be rejected — it would resolve to Application Support itself")
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("."),
                       "`.` must be rejected — current directory, not a child")
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace(".."),
                       "`..` must be rejected — escapes Application Support")
    }

    func testRejectsPathSeparatorsAndTraversal() {
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("foo/bar"),
                       "a `/` must be rejected — would create a nested path, not a single component")
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("../Orchestrator"),
                       "a `..` segment must be rejected even when other chars are safe")
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("/etc"),
                       "an absolute-looking value must be rejected")
    }

    func testRejectsWhitespaceAndOtherUnsafeChars() {
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("has space"))
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("tab\tname"))
        XCTAssertFalse(AppSupportNamespace.isSafeNamespace("name\u{0}null"))
    }

    func testTheLabBundleIsItsOwnNamespaceAndFlavor() {
        XCTAssertTrue(AppFlavor.bundleNames.contains("OrchestratorLab"),
                      "OrchestratorLab.app must get its own Application Support tree, not the live one")
        XCTAssertEqual(AppFlavor(namespace: "OrchestratorLab"), .lab)
        XCTAssertEqual(AppFlavor(namespace: "Orchestrator"), .production)
        XCTAssertEqual(AppFlavor(namespace: "OrchestratorTest"), .test)
        XCTAssertEqual(AppFlavor(namespace: "OrchestratorCoreTests"), .test)
    }
}
