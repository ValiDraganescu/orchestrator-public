import Foundation
import XCTest
@testable import OrchestratorCore

/// `addChild(ofRoot:initialCwd:)` — the seam the treemap's "Open Terminal
/// Here" spawns through.
///
/// The point of the parameter is that the shell *starts* in that directory:
/// `Session.resume` launches in `session.cwd`, so the cwd has to be on the
/// session before `wireAndResume` runs, not assigned afterwards. Constructing
/// through `TerminalSession(initialCwd:)` is what guarantees that, and it is
/// also what makes `autoTitle` derive from the new directory rather than the
/// project root — both asserted below.
///
/// Namespace safety mirrors `CreateWorktreeCommandTests`: `activate()` before
/// `TerminalStore()` redirects every persistence root, and the root is
/// appended to `store.roots` directly rather than via `addRoot` (which would
/// `scheduleSave()`).
@MainActor
final class StoreInitialCwdTests: XCTestCase {

    private var store: TerminalStore!
    private var repo: URL!

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        repo = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("store-initial-cwd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        store = TerminalStore()
    }

    override func tearDown() async throws {
        if let repo { try? FileManager.default.removeItem(at: repo) }
        store = nil
        try await super.tearDown()
    }

    private func makeRoot() -> RootProject {
        let root = RootProject(id: UUID(), cwd: repo.path, defaultBranch: nil)
        store.roots.append(root)
        return root
    }

    func testInitialCwdSetsTheSessionCwdAndAutoTitle() {
        let root = makeRoot()

        let session = store.addChild(ofRoot: root, initialCwd: "/tmp", autoSelect: false)

        XCTAssertEqual(session.cwd, "/tmp",
                       "the shell must start in the folder the menu named")
        XCTAssertEqual(session.autoTitle, TerminalSession.title(fromPath: "/tmp"),
                       "autoTitle derives from the initial cwd, not the project root")
    }

    func testWithoutInitialCwdTheSessionStillStartsAtTheProjectRoot() {
        let root = makeRoot()

        let session = store.addChild(ofRoot: root, autoSelect: false)

        XCTAssertEqual(session.cwd, root.cwd,
                       "the default must keep every pre-existing caller's behaviour")
    }
}
