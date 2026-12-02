import XCTest
@testable import OrchestratorPasswordManager

/// Verify-side behaviour for PRD_21 TASK_3: a v3 vault refuses to unlock
/// when its header has been edited outside Orchestrator, and the refusal
/// is reported as the distinct `headerTamperedError` so the UI can render
/// a no-retry alert.
final class VaultHeaderHMACVerifyTests: XCTestCase {

    private let testPassword = "task-3-verify-pw"

    /// Stand up a real on-disk v3 vault, then close it so the test can
    /// re-open through the unlock path. Returns the directory so callers
    /// can mutate `header.json` between close and re-open.
    private func createAndCloseV3Vault() async throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-hmac-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = tempDir

        let db = VaultDatabase()
        try await db.create(password: testPassword)
        db.close()
        return tempDir
    }

    override func tearDown() {
        if let dir = VaultDatabase.testVaultDirectoryOverride {
            try? FileManager.default.removeItem(at: dir)
        }
        VaultDatabase.testVaultDirectoryOverride = nil
        super.tearDown()
    }

    /// Re-serialize a `VaultHeader` to disk without going through
    /// `VaultDatabase.writeHeaderStampingHMAC` (which would re-stamp the
    /// HMAC and defeat the tamper). This is the raw bytes-to-disk path.
    private func writeRaw(_ header: VaultHeader) throws {
        let bytes = try header.serialize()
        try bytes.write(to: VaultDatabase.vaultURL, options: .atomic)
    }

    // MARK: - Happy path

    func testV3UnlockSucceedsWithValidHMAC() async throws {
        _ = try await createAndCloseV3Vault()

        let db = VaultDatabase()
        try await db.open(password: testPassword)
        defer { db.close() }

        XCTAssertNotNil(db.encryptionKey)
        XCTAssertNotNil(db.headerHMACKey,
                        "successful v3 unlock must cache the HMAC key for subsequent re-stamps")
    }

    // MARK: - Tamper detection

    /// Mutate a SIGNED field that does NOT affect key derivation
    /// (`lastSeenRev`), keep the original `headerHMAC` string. The
    /// canonical bytes change but the stored tag is the old one → verify
    /// fails. This is the realistic on-disk-edit attack: the attacker
    /// flipped a byte in the signed scope without re-deriving keys.
    ///
    /// `kdf.iterations` would also be a signed-field flip, but the brief's
    /// "iterations" example trips `wrongPassword` first (the vault-key
    /// derivation depends on iterations, so token-decrypt breaks before
    /// the HMAC check runs). `lastSeenRev` is signed but key-irrelevant —
    /// the right surface for a pure HMAC test.
    func testV3UnlockFailsWithTamperedSignedField() async throws {
        _ = try await createAndCloseV3Vault()

        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        // Flip lastSeenRev: nil → 42. This is in the signed canonical bytes
        // but not used by any Argon2 derivation, so wrongPassword can't fire.
        XCTAssertNil(header.lastSeenRev, "fresh vault has no lastSeenRev")
        header.lastSeenRev = 42
        try writeRaw(header)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            assertHeaderTampered(error)
        }
        XCTAssertNil(db.headerHMACKey, "failed verify must not cache the HMAC key")
        XCTAssertNil(db.encryptionKey, "failed verify must not cache the encryption key")
    }

    /// Replace the stored `headerHMAC` with a different valid 32-byte
    /// base64 string. Every other field is untouched. The verify
    /// recomputes against the (unchanged) canonical bytes and gets the
    /// original tag, which won't match the planted one → tamper.
    func testV3UnlockFailsWithReplacedHMAC() async throws {
        _ = try await createAndCloseV3Vault()

        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        let original = try XCTUnwrap(header.headerHMAC)
        // Build a 32-byte tag that differs from the original in every byte.
        let originalBytes = try XCTUnwrap(Data(base64Encoded: original))
        let flipped = Data(originalBytes.map { ~$0 })
        header.headerHMAC = flipped.base64EncodedString()
        try writeRaw(header)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            assertHeaderTampered(error)
        }
    }

    func testV3HeaderMissingHMACThrowsTampered() async throws {
        _ = try await createAndCloseV3Vault()

        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertNotNil(header.headerHMAC, "precondition: TASK_2 stamps it")
        header.headerHMAC = nil  // omit-when-nil encoder → field absent from JSON
        try writeRaw(header)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            assertHeaderTampered(error)
        }
    }

    func testV3HeaderCorruptedHMACBase64() async throws {
        _ = try await createAndCloseV3Vault()

        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        // Valid base64 that decodes to 16 bytes — wrong size for HMAC-SHA256.
        header.headerHMAC = Data(repeating: 0xAB, count: 16).base64EncodedString()
        try writeRaw(header)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            assertHeaderTampered(error)
        }
    }

    func testV3HeaderHMACNotValidBase64ThrowsTampered() async throws {
        _ = try await createAndCloseV3Vault()

        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        // Not base64-decodable: '!' is outside the alphabet.
        header.headerHMAC = "!!!not-base-64!!!"
        try writeRaw(header)

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: testPassword)) { error in
            assertHeaderTampered(error)
        }
    }

    // MARK: - Wrong password — token check fires first

    func testV3UnlockWithWrongPasswordStillThrowsWrongPassword() async throws {
        _ = try await createAndCloseV3Vault()

        let db = VaultDatabase()
        await XCTAssertThrowsErrorAsync(try await db.open(password: "definitely-not-the-pw")) { error in
            // Token check fires before HMAC verify; the user gets the
            // existing wrongPassword error, not the tamper alert.
            if case VaultError.wrongPassword = error { } else {
                XCTFail("expected VaultError.wrongPassword, got \(error)")
            }
        }
    }

    // MARK: - Cached key usable post-unlock

    /// AC: after unlock, `headerHMACKey` is populated AND can re-stamp the
    /// header. `updateHeaderLastSeenRev` is the existing chokepoint that
    /// exercises the cached key path (TASK_2).
    func testV3UnlockCachesHeaderHMACKeyUsableForReStamp() async throws {
        _ = try await createAndCloseV3Vault()

        let db = VaultDatabase()
        try await db.open(password: testPassword)
        defer { db.close() }

        XCTAssertNotNil(db.headerHMACKey)

        // Re-stamp via the public chokepoint; if the cached key were
        // wrong or nil, this throws. Then re-read and verify against an
        // independently-derived key — the new stamp must be valid.
        try db.updateHeaderLastSeenRev(99)
        let reread = try VaultHeader.read(from: VaultDatabase.vaultURL)
        XCTAssertEqual(reread.lastSeenRev, 99)
        let storedB64 = try XCTUnwrap(reread.headerHMAC)
        let storedTag = try XCTUnwrap(Data(base64Encoded: storedB64))
        let independentKey = try VaultCrypto.deriveHeaderHMACKey(
            password: testPassword, kdfParams: reread.kdf
        )
        XCTAssertTrue(
            try VaultCrypto.verifyHeaderHMAC(
                header: reread, hmacKey: independentKey, expected: storedTag
            ),
            "post-unlock re-stamp must produce a header that verifies"
        )
    }

    // MARK: - PasswordManagerError mapping

    func testPasswordManagerErrorMapsTamperToHeaderTampered() async throws {
        _ = try await createAndCloseV3Vault()
        var header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        header.lastSeenRev = 99
        try writeRaw(header)

        let vm = await PasswordManagerViewModel()
        await XCTAssertThrowsErrorAsync(try await vm.unlock(password: testPassword)) { error in
            // The viewmodel must surface a DISTINCT case from
            // unlockFailed(_:) so the UI layer can render the no-retry
            // alert. Asserting the case (not just the message) is what
            // keeps the contract observable.
            XCTAssertEqual(error as? PasswordManagerError, .headerTampered)
        }
    }

    func testPasswordManagerErrorMapsWrongPasswordToUnlockFailed() async throws {
        _ = try await createAndCloseV3Vault()

        let vm = await PasswordManagerViewModel()
        await XCTAssertThrowsErrorAsync(try await vm.unlock(password: "wrong")) { error in
            // Anything that isn't a tamper must NOT collapse onto the
            // headerTampered case — otherwise the UI would show the
            // no-retry alert on a typo.
            XCTAssertNotEqual(error as? PasswordManagerError, .headerTampered)
            switch error as? PasswordManagerError {
            case .unlockFailed: break
            default: XCTFail("expected .unlockFailed, got \(error)")
            }
        }
    }
}

// MARK: - Assertion helper

/// `VaultError` isn't `Equatable` (it carries `String` payloads on several
/// cases), so pattern-match the case we care about. Pulled into a helper
/// because every tamper test asserts the same thing.
private func assertHeaderTampered(
    _ error: Error,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if case VaultError.headerTamperedError = error { return }
    XCTFail("expected VaultError.headerTamperedError, got \(error)", file: file, line: line)
}

// MARK: - Async throws helper

/// Async-friendly `XCTAssertThrowsError`. The XCTest version takes a
/// non-async autoclosure, so an `async throws` call has to be wrapped.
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
