import XCTest
@testable import OrchestratorCore

/// `Secrets.get` reads the keychain once per service per process and
/// serves the cache afterwards (absence included), so a spawn on the main
/// thread never waits on `SecItemCopyMatching` or its prompt again;
/// `set` / `delete` keep the cache in step. Uses a real service under the
/// tests' own suffix, so the real keychain is hit but never the user's item.
final class SecretsCacheTests: XCTestCase {
    private let service = Secrets.Service.nvdAPIKey

    override func setUp() {
        super.setUp()
        // Items of this process only: never the user's, never another test process's.
        Secrets.serviceSuffix = ".tests-\(getpid())"
        Secrets.delete(service)
        Secrets.resetCache()
    }

    override func tearDown() {
        Secrets.delete(service)
        Secrets.resetCache()
        Secrets.serviceSuffix = ""
        super.tearDown()
    }

    func testOneKeychainReadPerServiceEvenWhenAbsent() {
        let before = Secrets.keychainReads
        XCTAssertNil(Secrets.get(service))
        XCTAssertNil(Secrets.get(service))
        XCTAssertNil(Secrets.get(service))
        XCTAssertEqual(Secrets.keychainReads - before, 1, "absence is cached too")
    }

    func testSetAndDeleteUpdateTheCacheWithoutARead() {
        _ = Secrets.get(service)
        let before = Secrets.keychainReads
        XCTAssertTrue(Secrets.set(service, value: "first"))
        XCTAssertEqual(Secrets.get(service), "first")
        XCTAssertTrue(Secrets.set(service, value: " second "))
        XCTAssertEqual(Secrets.get(service), "second", "trimmed like the keychain value")
        XCTAssertTrue(Secrets.delete(service))
        XCTAssertNil(Secrets.get(service))
        XCTAssertTrue(Secrets.set(service, value: "third"))
        XCTAssertTrue(Secrets.set(service, value: "  "), "empty deletes")
        XCTAssertNil(Secrets.get(service))
        XCTAssertEqual(Secrets.keychainReads, before, "no round-trip after a write")
    }

    func testResetForgetsAndWarmReadsAgain() {
        XCTAssertTrue(Secrets.set(service, value: "stored"))
        Secrets.resetCache()
        let before = Secrets.keychainReads
        Secrets.warm([service])
        XCTAssertEqual(Secrets.keychainReads - before, 1)
        XCTAssertEqual(Secrets.get(service), "stored")
        XCTAssertEqual(Secrets.keychainReads - before, 1, "warm filled the cache")
    }
}
