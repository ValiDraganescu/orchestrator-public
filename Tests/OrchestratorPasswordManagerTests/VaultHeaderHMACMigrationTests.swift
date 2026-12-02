import XCTest
@testable import OrchestratorPasswordManager

/// Legacy v2 → v3 one-shot migration on unlock (PRD_21 TASK_4). The
/// migration runs after the verification-token check and TASK_3's verify
/// gate, so the password is already proven correct by the time the
/// rewrite fires.
final class VaultHeaderHMACMigrationTests: XCTestCase {

    private let testPassword = "task-4-migration-pw"

    // MARK: - Setup helpers

    /// Create a real v3 vault, then in-place rewrite header.json into a
    /// v2 shape (version=2, headerHMAC=nil). Reuses the v3-created kdf +
    /// verificationToken so the unlock-side token decrypt still succeeds
    /// under the same password. Returns the rewritten v2 header value so
    /// callers can build follow-up scenarios from it.
    @discardableResult
    private func createAndDowngradeToV2() async throws -> VaultHeader {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-hmac-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = tempDir

        let db = VaultDatabase()
        try await db.create(password: testPassword)
        let v3 = try VaultHeader.read(from: VaultDatabase.vaultURL)
        db.close()

        let v2 = VaultHeader(
            version: 2,
            kdf: v3.kdf,
            verificationToken: v3.verificationToken,
            lastSeenRev: nil,
            headerHMAC: nil
        )
        let bytes = try v2.serialize()
        try bytes.write(to: VaultDatabase.vaultURL, options: .atomic)
        return v2
    }

    override func tearDown() {
        if let dir = VaultDatabase.testVaultDirectoryOverride {
            // Restore writability so cleanup doesn't fail after the
            // read-only-write-failure test.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: dir.path
            )
            try? FileManager.default.removeItem(at: dir)
        }
        VaultDatabase.testVaultDirectoryOverride = nil
        super.tearDown()
    }

    // MARK: - First-unlock migrates

    func testV2VaultUnlocksAndMigratesToV3OnFirstUnlock() async throws {
        _ = try await createAndDowngradeToV2()

        let db = VaultDatabase()
        try await db.open(password: testPassword)
        defer { db.close() }

        let after = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(after.version, 3, "first unlock migrates v2 → v3")
        let tagB64 = try XCTUnwrap(after.headerHMAC, "migrated header must carry an HMAC")
        let tagBytes = try XCTUnwrap(Data(base64Encoded: tagB64))
        XCTAssertEqual(tagBytes.count, 32)

        XCTAssertNotNil(db.headerHMACKey, "unlock must cache the HMAC key")
        XCTAssertNil(db.lastMigrationWarning,
                     "successful migration must not surface a warning")
    }

    // MARK: - Second unlock is byte-identical (one-shot)

    func testSecondUnlockOfMigratedV2DoesNotRewriteHeader() async throws {
        _ = try await createAndDowngradeToV2()

        // First unlock: migrates.
        let db1 = VaultDatabase()
        try await db1.open(password: testPassword)
        db1.close()
        let afterFirstUnlock = try Data(contentsOf: VaultDatabase.vaultURL)

        // Second unlock: must be a pure TASK_3 verify, no rewrite.
        let db2 = VaultDatabase()
        try await db2.open(password: testPassword)
        defer { db2.close() }
        let afterSecondUnlock = try Data(contentsOf: VaultDatabase.vaultURL)

        XCTAssertEqual(afterFirstUnlock, afterSecondUnlock,
                       "migration is one-shot — a fully-stamped v3 header must not be rewritten on subsequent unlocks")
    }

    // MARK: - v2 already carries a HMAC

    /// AC: a v2 header that's been hand-edited to carry a HMAC matching
    /// the canonical content unlocks successfully and is NOT rewritten
    /// (treated as already integrity-stamped, per the brief's "no
    /// migration write — already integrity-stamped" line).
    func testV2WithCorrectHMACUnlocksWithoutMigration() async throws {
        // Build the v2-without-HMAC shape and the matching key.
        let v2 = try await createAndDowngradeToV2()
        let hmacKey = try VaultCrypto.deriveHeaderHMACKey(
            password: testPassword, kdfParams: v2.kdf
        )
        let tag = try VaultCrypto.computeHeaderHMAC(header: v2, hmacKey: hmacKey)
        let signed = VaultHeader(
            version: 2,
            kdf: v2.kdf,
            verificationToken: v2.verificationToken,
            lastSeenRev: v2.lastSeenRev,
            headerHMAC: tag.base64EncodedString()
        )
        let bytes = try signed.serialize()
        try bytes.write(to: VaultDatabase.vaultURL, options: .atomic)
        let beforeUnlock = try Data(contentsOf: VaultDatabase.vaultURL)

        // Unlock: passes TASK_3 verify (version<3 but headerHMAC!=nil → gate
        // fires per the defensive branch). The migration branch is gated on
        // `headerHMAC == nil`, so a v2-with-HMAC doesn't trigger a rewrite.
        let db = VaultDatabase()
        try await db.open(password: testPassword)
        defer { db.close() }

        let afterUnlock = try Data(contentsOf: VaultDatabase.vaultURL)
        XCTAssertEqual(beforeUnlock, afterUnlock,
                       "v2 with a valid HMAC is already integrity-stamped — must not be rewritten")
        let reparsed = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(reparsed.version, 2, "unmodified v2-with-HMAC stays at v2")
    }

    // MARK: - v2 with WRONG HMAC is tamper

    func testV2WithWrongHMACFailsWithTamperedError() async throws {
        let v2 = try await createAndDowngradeToV2()

        // Plant a syntactically valid 32-byte base64 tag that doesn't
        // match any canonical-bytes derivation — i.e. a deliberate wrong
        // HMAC. The defensive verify branch must catch this.
        let bogusTag = Data(repeating: 0xCC, count: 32).base64EncodedString()
        let tampered = VaultHeader(
            version: 2,
            kdf: v2.kdf,
            verificationToken: v2.verificationToken,
            lastSeenRev: v2.lastSeenRev,
            headerHMAC: bogusTag
        )
        let bytes = try tampered.serialize()
        try bytes.write(to: VaultDatabase.vaultURL, options: .atomic)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            if case VaultError.headerTamperedError = error { return }
            XCTFail("expected VaultError.headerTamperedError, got \(error)")
        }
    }

    // MARK: - Migration write failure is fail-open

    /// AC: if the migration write itself fails (e.g. read-only fs during
    /// the rewrite), the user still unlocks, the next unlock retries, and
    /// a non-blocking warning is surfaced. Reproduced by chmod'ing the
    /// vault directory to remove write permission AFTER the v2 header is
    /// written but BEFORE the unlock attempt.
    func testV2MigrationWriteFailureStillAllowsUnlock() async throws {
        _ = try await createAndDowngradeToV2()
        let dir = try XCTUnwrap(VaultDatabase.testVaultDirectoryOverride)

        // Snapshot the v2 header so we can assert "no rewrite happened".
        let beforeBytes = try Data(contentsOf: VaultDatabase.vaultURL)

        // Strip write permission on the directory — atomic-write goes
        // through a tmp-file-and-rename, which the kernel rejects on a
        // read-only parent dir. This is the same failure shape a
        // root-owned or full disk would produce in production.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: dir.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: dir.path
            )
        }

        let db = VaultDatabase()
        try await db.open(password: testPassword)
        defer { db.close() }

        // Unlock succeeded despite the write failure.
        XCTAssertNotNil(db.encryptionKey, "unlock must succeed even when migration fails")
        XCTAssertNotNil(db.headerHMACKey, "HMAC key still cached for in-session writes")
        XCTAssertNotNil(db.lastMigrationWarning,
                        "migration write failure must surface a warning so the UI can show it")

        // On-disk header must be unchanged — fail-open means stay at v2.
        let afterBytes = try Data(contentsOf: VaultDatabase.vaultURL)
        XCTAssertEqual(beforeBytes, afterBytes,
                       "failed migration must NOT mangle the existing v2 header")
        let stillV2 = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(stillV2.version, 2)
        XCTAssertNil(stillV2.headerHMAC)
    }

    // MARK: - Viewmodel propagates the warning

    func testViewmodelPropagatesMigrationWarningOnUnlock() async throws {
        _ = try await createAndDowngradeToV2()
        let dir = try XCTUnwrap(VaultDatabase.testVaultDirectoryOverride)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: dir.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: dir.path
            )
        }

        let vm = await PasswordManagerViewModel()
        try await vm.unlock(password: testPassword)

        await MainActor.run {
            // The warning must reach the viewmodel — that's the surface
            // the UI binds against. If this is nil the user gets a silent
            // failure on next unlock, which the PRD specifically forbids.
            XCTAssertNotNil(vm.headerMigrationWarning,
                            "viewmodel must surface the database's lastMigrationWarning")
        }
    }
}

// MARK: - Async throws helper

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (_ error: Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Expected expression to throw", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
