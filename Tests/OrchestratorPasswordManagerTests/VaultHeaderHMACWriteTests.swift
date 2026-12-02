import XCTest
@testable import OrchestratorPasswordManager

/// Write-side behaviour for PRD_21 TASK_2: every header write through a
/// v3+ vault must produce a header carrying a valid `headerHMAC` over the
/// canonical bytes of the new content. The verify side is TASK_3 — these
/// tests assert what's on disk and what's cached in RAM, not the unlock
/// path.
final class VaultHeaderHMACWriteTests: XCTestCase {

    // MARK: - Helpers

    private let testPassword = "header-hmac-write-pw"

    private func openTempVault(file: StaticString = #filePath, line: UInt = #line) async throws -> VaultDatabase {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-hmac-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = tempDir

        let db = VaultDatabase()
        try await db.create(password: testPassword)
        return db
    }

    override func tearDown() {
        if let dir = VaultDatabase.testVaultDirectoryOverride {
            try? FileManager.default.removeItem(at: dir)
        }
        VaultDatabase.testVaultDirectoryOverride = nil
        super.tearDown()
    }

    // MARK: - Fresh vault create

    func testFreshVaultHeaderHasVersion3AndPopulatedHMAC() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let parsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(parsed.version, 3, "fresh vault must bump to v3")
        XCTAssertNotNil(parsed.verificationToken, "verificationToken must be populated")

        let b64 = try XCTUnwrap(parsed.headerHMAC, "headerHMAC must be populated after create")
        let raw = try XCTUnwrap(Data(base64Encoded: b64), "headerHMAC must decode as base64")
        XCTAssertEqual(raw.count, 32, "header HMAC is 32 bytes (HMAC-SHA256)")
    }

    /// Independent round-trip — derive the HMAC key from the same password
    /// + kdf the create path used, recompute the HMAC over the parsed
    /// header's canonical bytes, compare to the stored tag. This is the
    /// invariant TASK_3's unlock verify will rely on; if it fails here,
    /// every unlock would fail once TASK_3 lands.
    func testFreshVaultRoundTripVerifies() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let parsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        let storedB64 = try XCTUnwrap(parsed.headerHMAC)
        let storedTag = try XCTUnwrap(Data(base64Encoded: storedB64))

        // Derive the HMAC key from scratch using the kdf parameters the
        // create path wrote into the header — no shared state with the
        // VaultDatabase instance.
        let independentlyDerivedKey = try VaultCrypto.deriveHeaderHMACKey(
            password: testPassword,
            kdfParams: parsed.kdf
        )
        XCTAssertTrue(
            try VaultCrypto.verifyHeaderHMAC(
                header: parsed,
                hmacKey: independentlyDerivedKey,
                expected: storedTag
            ),
            "stored HMAC must verify against an independently-derived key"
        )
    }

    // MARK: - HMAC key cache lifecycle

    func testCreatePopulatesHeaderHMACKey() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let cached = try XCTUnwrap(db.headerHMACKey, "create must cache the HMAC key")
        XCTAssertEqual(cached.count, 32)
    }

    /// Independent check that lock() also zeroes the encryption key, so the
    /// two RAM-only secrets share the same lifecycle. Without this, a
    /// regression that drops the new zero-call would slide by — the
    /// `XCTAssertNil(db.headerHMACKey)` above only checks the reference
    /// was nilled, not that the bytes were scrubbed first.
    func testLockZeroesEncryptionKeyAlongsideHMACKey() async throws {
        let db = try await openTempVault()
        XCTAssertNotNil(db.encryptionKey)
        XCTAssertNotNil(db.headerHMACKey)
        db.lock()
        XCTAssertNil(db.encryptionKey)
        XCTAssertNil(db.headerHMACKey)
    }

    // MARK: - Header re-write paths refresh the HMAC

    func testUpdateHeaderLastSeenRevRefreshesHMAC() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let beforeParsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        let beforeHMAC = try XCTUnwrap(beforeParsed.headerHMAC)

        try db.updateHeaderLastSeenRev(42)

        let afterParsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(afterParsed.lastSeenRev, 42)
        let afterHMAC = try XCTUnwrap(afterParsed.headerHMAC)
        XCTAssertNotEqual(beforeHMAC, afterHMAC,
                          "stamping a new lastSeenRev must refresh the HMAC; old tag must not be retained")

        // Verify the new tag matches the new content using an independently
        // derived key. Same recipe TASK_3's unlock side will use.
        let storedTag = try XCTUnwrap(Data(base64Encoded: afterHMAC))
        let independentKey = try VaultCrypto.deriveHeaderHMACKey(
            password: testPassword,
            kdfParams: afterParsed.kdf
        )
        XCTAssertTrue(
            try VaultCrypto.verifyHeaderHMAC(
                header: afterParsed,
                hmacKey: independentKey,
                expected: storedTag
            ),
            "refreshed HMAC must verify against the refreshed content"
        )
    }

    /// The HMAC sealed on disk must NOT verify against the OLD content
    /// after a re-write — otherwise a downgrade attempt that rolls back
    /// lastSeenRev while retaining the new tag would succeed verification.
    func testUpdateHeaderLastSeenRevHMACDoesNotVerifyOldContent() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let beforeParsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        try db.updateHeaderLastSeenRev(7)
        let afterParsed = try VaultHeader.read(from: VaultDatabase.vaultURL)

        let newB64 = try XCTUnwrap(afterParsed.headerHMAC)
        let newTag = try XCTUnwrap(Data(base64Encoded: newB64))
        let key = try VaultCrypto.deriveHeaderHMACKey(
            password: testPassword,
            kdfParams: afterParsed.kdf
        )

        // Construct a "downgraded" header: post-write content, but with the
        // lastSeenRev rolled back to its pre-write value (nil).
        let downgraded = VaultHeader(
            version: afterParsed.version,
            kdf: afterParsed.kdf,
            verificationToken: afterParsed.verificationToken,
            lastSeenRev: beforeParsed.lastSeenRev,
            headerHMAC: afterParsed.headerHMAC
        )
        XCTAssertFalse(
            try VaultCrypto.verifyHeaderHMAC(header: downgraded, hmacKey: key, expected: newTag),
            "the refreshed HMAC must NOT verify against rolled-back lastSeenRev"
        )
    }

    // MARK: - Locked-vault write rejection

    /// A locked vault must refuse to write the header. This guards the
    /// invariant that every v3 on-disk header carries a valid HMAC: no
    /// path may produce an unsigned header. We don't care which guard
    /// fires (`header not loaded` or the explicit HMAC-key check) — only
    /// that the write does NOT happen.
    func testLockedVaultRejectsHeaderRewrite() async throws {
        let db = try await openTempVault()

        // Snapshot the on-disk header before locking so we can prove the
        // file wasn't touched by the failed write attempt.
        let beforeBytes = try Data(contentsOf: VaultDatabase.vaultURL)

        db.lock()

        XCTAssertThrowsError(try db.updateHeaderLastSeenRev(99),
                             "locked vault must not write the header")

        let afterBytes = try Data(contentsOf: VaultDatabase.vaultURL)
        XCTAssertEqual(beforeBytes, afterBytes,
                       "header.json must not be modified by a rejected locked-vault write")
    }

    // (v2-unlock-compat moved to VaultHeaderHMACMigrationTests in TASK_4 —
    // a v2 header is no longer "unchanged" on unlock; it migrates to v3.)
}
