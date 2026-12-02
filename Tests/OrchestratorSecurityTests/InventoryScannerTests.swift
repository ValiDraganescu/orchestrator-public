import XCTest
@testable import OrchestratorSecurity

/// `LockfileScanner` over a temp checkout and `InventoryWatcher`'s filter,
/// debounce and real FSEvents delivery.
final class InventoryScannerTests: XCTestCase {
    private func makeCheckout() -> String {
        let root = InventoryFixtures.temporaryDirectory(self) + "/repo"
        let fx = InventoryFixtures.self
        fx.write(fx.text("pnpm-v9/pnpm-lock.yaml"), to: root + "/pnpm-lock.yaml")
        fx.write(fx.text("pnpm-v9/package.json"), to: root + "/package.json")
        fx.write(fx.text("go-replace/go.mod"), to: root + "/services/api/go.mod")
        fx.write(fx.text("docker/Dockerfile.visit"), to: root + "/Dockerfile")
        fx.write(fx.text("docker/compose.yaml"), to: root + "/deploy/compose.yaml")
        // Skipped places.
        fx.write(fx.text("npm-v2/package-lock.json"), to: root + "/node_modules/x/package-lock.json")
        fx.write(fx.text("cargo/Cargo.lock"), to: root + "/Vendor/thing/Cargo.lock")
        fx.write(fx.text("cargo/Cargo.lock"), to: root + "/.hidden/Cargo.lock")
        fx.write(fx.text("cargo/Cargo.lock"), to: root + "/target/Cargo.lock")
        // A nested checkout (worktree / submodule): has its own .git.
        fx.write("gitdir: ../../.git/worktrees/x", to: root + "/nested/.git")
        fx.write(fx.text("composer/composer.lock"), to: root + "/nested/composer.lock")
        // Depth 5 is in, depth 6 is out.
        fx.write(fx.text("requirements/requirements.txt"), to: root + "/a/b/c/d/e/requirements.txt")
        fx.write(fx.text("requirements/requirements.txt"), to: root + "/a/b/c/d/e/f/requirements.txt")
        // Broken file: a problem, not a failure.
        fx.write("{ not json", to: root + "/broken/composer.lock")
        // Bare manifest without a lockfile: not scanned.
        fx.write("{}", to: root + "/docs/package.json")
        return root
    }

    func testFindTrackedFilesHonoursSkipsAndDepth() {
        let root = makeCheckout()
        XCTAssertEqual(LockfileScanner.findTrackedFiles(root: root), [
            "Dockerfile",
            "a/b/c/d/e/requirements.txt",
            "broken/composer.lock",
            "deploy/compose.yaml",
            "pnpm-lock.yaml",
            "services/api/go.mod",
        ])
    }

    func testScanParsesEverythingAndReportsProblems() async {
        let root = makeCheckout()
        let projectID = UUID()
        let result = await LockfileScanner.scan(checkoutPath: root, projectID: projectID)
        XCTAssertEqual(result.files.map(\.path), ["Dockerfile", "a/b/c/d/e/requirements.txt", "deploy/compose.yaml", "pnpm-lock.yaml", "services/api/go.mod"])
        XCTAssertEqual(result.problems.map(\.source), ["broken/composer.lock"])
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: root)
        XCTAssertTrue(result.items.allSatisfy { $0.scope == scope })
        XCTAssertEqual(result.items.first { $0.name == "three" }?.source, "pnpm-lock.yaml")
        XCTAssertTrue(result.items.first { $0.name == "three" }?.direct == true, "manifest beside the lockfile read")
        XCTAssertEqual(result.items.first { $0.name == "stdlib" }?.source, "services/api/go.mod")
        XCTAssertEqual(result.items.filter { $0.ecosystem == .dockerImage }.map(\.name).sorted(),
                       ["localhost:5000/acme/thing", "node", "postgres", "valkey/valkey"])
        XCTAssertEqual(result.composeBuilds, ["deploy/services/api/Dockerfile.prod", "deploy/services/worker/Dockerfile"])
    }

    func testScanOfMissingDirectoryIsEmpty() async {
        let result = await LockfileScanner.scan(checkoutPath: "/nonexistent/\(UUID())", projectID: UUID())
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.problems.isEmpty)
    }

    // MARK: watcher

    func testWatcherPathFilter() {
        let roots = ["/p/main", "/p/main-worktrees/feature", "/q"]
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/pnpm-lock.yaml", roots: roots), "/p/main")
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/.orchestrator/security-mitigations.json", roots: roots), "/p/main",
                       "the mitigations file is tracked although it sits in a hidden directory")
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/.orchestrator/other.json", roots: roots))
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/api/package.json", roots: roots), "/p/main")
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/deploy/Dockerfile.prod", roots: roots), "/p/main")
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main-worktrees/feature/go.mod", roots: roots), "/p/main-worktrees/feature")
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/node_modules/x/package.json", roots: roots))
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/.git/index", roots: roots))
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/src/index.ts", roots: roots))
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/elsewhere/go.mod", roots: roots))
        XCTAssertNil(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/1/2/3/4/5/6/go.mod", roots: roots), "deeper than the scan")
        XCTAssertEqual(InventoryWatcher.checkoutRoot(forChangedPath: "/p/main/1/2/3/4/5/go.mod", roots: roots), "/p/main")
    }

    func testWatcherDebouncesPerCheckout() {
        let fired = expectation(description: "two checkouts fire once each")
        fired.expectedFulfillmentCount = 2
        let seen = SeenRoots()
        let watcher = InventoryWatcher(debounce: 0.2) { root in
            seen.append(root)
            fired.fulfill()
        }
        let dir = InventoryFixtures.temporaryDirectory(self)
        let a = dir + "/a", b = dir + "/b"
        for d in [a, b] { try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        watcher.watch(roots: [a, b])
        for _ in 0..<5 { watcher.handle(paths: [a + "/go.mod", a + "/sub/package.json", b + "/Cargo.lock"], mustRescan: false) }
        watcher.handle(paths: [a + "/node_modules/x/package.json"], mustRescan: false)
        wait(for: [fired], timeout: 3)
        XCTAssertEqual(Set(seen.values), [a, b])
        XCTAssertEqual(seen.values.count, 2)
    }

    func testWatcherFiresOnARealLockfileWrite() {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let root = dir + "/repo"
        try! FileManager.default.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        let fired = expectation(description: "FSEvents delivered")
        fired.assertForOverFulfill = false
        let watcher = InventoryWatcher(debounce: 0.3) { changed in
            XCTAssertEqual(changed, (root as NSString).standardizingPath)
            fired.fulfill()
        }
        watcher.watch(roots: [root])
        // Give the stream a moment to start before writing.
        Thread.sleep(forTimeInterval: 0.5)
        InventoryFixtures.write("module x\n\ngo 1.22\n", to: root + "/sub/go.mod")
        wait(for: [fired], timeout: 15)
        _ = watcher.watchedRoots
    }
}

private final class SeenRoots: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String] = []
    func append(_ r: String) { lock.lock(); roots.append(r); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return roots }
}
