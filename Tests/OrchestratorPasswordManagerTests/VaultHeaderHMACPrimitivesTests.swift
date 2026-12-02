import XCTest
@testable import OrchestratorPasswordManager

/// Primitives for the PRD_21 header-integrity HMAC. Verified at the unit
/// level because these three functions are the trust root for every
/// downstream task in the PRD — a regression here would silently let a
/// tampered header pass verification, or let a "verified" header drift
/// from the bytes we actually signed.
final class VaultHeaderHMACPrimitivesTests: XCTestCase {

    // MARK: - Helpers

    /// Reduced-cost KDF parameters so the Argon2 calls don't dominate test
    /// runtime. Matches the spirit of the PRD_20 tests (which use the
    /// default cost — fine for one-off derivations, painful for a suite
    /// that does several per test). The C library rejects memory < 8 KiB
    /// for parallelism=4, so 8 KiB is the floor.
    private func cheapKDF(saltByte: UInt8 = 0x11) -> VaultCrypto.KDFParameters {
        VaultCrypto.KDFParameters(
            salt: Data(repeating: saltByte, count: 32),
            iterations: 1,
            memory: 32,        // 32 KiB — Argon2id requires >= 8 * parallelism KiB
            parallelism: 4
        )
    }

    private func headerWithCheapKDF(
        verificationToken: String? = "vtok",
        lastSeenRev: Int64? = 7,
        headerHMAC: String? = nil,
        saltByte: UInt8 = 0x11
    ) -> VaultHeader {
        VaultHeader(
            kdf: cheapKDF(saltByte: saltByte),
            verificationToken: verificationToken,
            lastSeenRev: lastSeenRev,
            headerHMAC: headerHMAC
        )
    }

    // MARK: - deriveHeaderHMACKey

    func testDeriveHeaderHMACKeyReturns32Bytes() throws {
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: cheapKDF())
        XCTAssertEqual(key.count, 32)
    }

    func testDeriveHeaderHMACKeyDeterministic() throws {
        let kdf = cheapKDF()
        let k1 = try VaultCrypto.deriveHeaderHMACKey(password: "correct horse", kdfParams: kdf)
        let k2 = try VaultCrypto.deriveHeaderHMACKey(password: "correct horse", kdfParams: kdf)
        XCTAssertEqual(k1, k2, "same inputs must produce identical key")
    }

    func testDeriveHeaderHMACKeyDifferentPasswords() throws {
        let kdf = cheapKDF()
        let k1 = try VaultCrypto.deriveHeaderHMACKey(password: "pw-one", kdfParams: kdf)
        let k2 = try VaultCrypto.deriveHeaderHMACKey(password: "pw-two", kdfParams: kdf)
        XCTAssertNotEqual(k1, k2)
    }

    func testDeriveHeaderHMACKeyDifferentSalts() throws {
        let k1 = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: cheapKDF(saltByte: 0xAA))
        let k2 = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: cheapKDF(saltByte: 0xBB))
        XCTAssertNotEqual(k1, k2)
    }

    /// Domain separation is the entire point of this derivation — without
    /// the tag, the header-HMAC key would equal the vault-encryption key,
    /// and any leak of one would compromise the other. Verifies the
    /// derivation produces different output from `deriveKey` for the same
    /// `(password, kdf)` even with identical Argon2 parameters.
    func testDeriveHeaderHMACKeyDiffersFromDeriveKey() throws {
        // Use the same Argon2 cost as deriveHeaderHMACKey would on the same
        // KDFParameters' salt, so the only difference is the domain-tag prefix
        // on the password input.
        let salt = Data(repeating: 0x33, count: 32)
        let hmacKDF = VaultCrypto.KDFParameters(
            salt: salt,
            iterations: VaultCrypto.headerHMACIterations,
            memory: VaultCrypto.headerHMACMemory,
            parallelism: VaultCrypto.headerHMACParallelism
        )
        let hmacKey = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: hmacKDF)
        let vaultKey = try VaultCrypto.deriveKey(password: "pw", parameters: hmacKDF)
        XCTAssertNotEqual(hmacKey, vaultKey,
                          "domain-separation tag must produce a different key than the bare-password derivation")
    }

    // MARK: - canonicalHeaderBytesForHMAC

    func testCanonicalBytesByteStableAcrossCalls() throws {
        let header = headerWithCheapKDF()
        let a = try VaultCrypto.canonicalHeaderBytesForHMAC(header: header)
        let b = try VaultCrypto.canonicalHeaderBytesForHMAC(header: header)
        XCTAssertEqual(a, b)
    }

    /// `headerHMAC` must be excluded from the signed scope — otherwise we
    /// couldn't write the HMAC into the same header it authenticates.
    func testCanonicalBytesIgnoreHeaderHMACField() throws {
        let unsigned = headerWithCheapKDF(headerHMAC: nil)
        let signed = headerWithCheapKDF(headerHMAC: "AAAA-pretend-tag-AAAA")
        let a = try VaultCrypto.canonicalHeaderBytesForHMAC(header: unsigned)
        let b = try VaultCrypto.canonicalHeaderBytesForHMAC(header: signed)
        XCTAssertEqual(a, b, "headerHMAC must be cleared before canonical encoding")
    }

    /// The canonical bytes must cover the fields the PRD says they cover —
    /// version, kdf, verificationToken, lastSeenRev. Flipping each one must
    /// change the output. (Excluding `headerHMAC`, which is asserted above.)
    func testCanonicalBytesChangeWhenSignedFieldsChange() throws {
        let base = headerWithCheapKDF()
        let baseBytes = try VaultCrypto.canonicalHeaderBytesForHMAC(header: base)

        let differentVersion = VaultHeader(
            version: base.version + 1,
            kdf: base.kdf,
            verificationToken: base.verificationToken,
            lastSeenRev: base.lastSeenRev
        )
        XCTAssertNotEqual(
            try VaultCrypto.canonicalHeaderBytesForHMAC(header: differentVersion),
            baseBytes
        )

        let differentKDFSalt = VaultHeader(
            version: base.version,
            kdf: cheapKDF(saltByte: 0x99),
            verificationToken: base.verificationToken,
            lastSeenRev: base.lastSeenRev
        )
        XCTAssertNotEqual(
            try VaultCrypto.canonicalHeaderBytesForHMAC(header: differentKDFSalt),
            baseBytes
        )

        let differentToken = VaultHeader(
            version: base.version,
            kdf: base.kdf,
            verificationToken: "other-token",
            lastSeenRev: base.lastSeenRev
        )
        XCTAssertNotEqual(
            try VaultCrypto.canonicalHeaderBytesForHMAC(header: differentToken),
            baseBytes
        )

        let differentRev = VaultHeader(
            version: base.version,
            kdf: base.kdf,
            verificationToken: base.verificationToken,
            lastSeenRev: (base.lastSeenRev ?? 0) + 1
        )
        XCTAssertNotEqual(
            try VaultCrypto.canonicalHeaderBytesForHMAC(header: differentRev),
            baseBytes
        )
    }

    // MARK: - computeHeaderHMAC / verifyHeaderHMAC

    func testComputeHeaderHMACReturns32Bytes() throws {
        let header = headerWithCheapKDF()
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: header.kdf)
        let tag = try VaultCrypto.computeHeaderHMAC(header: header, hmacKey: key)
        XCTAssertEqual(tag.count, 32)
    }

    func testVerifyHeaderHMACAcceptsMatchingTag() throws {
        let header = headerWithCheapKDF()
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: header.kdf)
        let tag = try VaultCrypto.computeHeaderHMAC(header: header, hmacKey: key)
        XCTAssertTrue(try VaultCrypto.verifyHeaderHMAC(header: header, hmacKey: key, expected: tag))
    }

    func testVerifyHeaderHMACRejectsTamperedHeader() throws {
        let original = headerWithCheapKDF(verificationToken: "vtok", lastSeenRev: 7)
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: original.kdf)
        let tag = try VaultCrypto.computeHeaderHMAC(header: original, hmacKey: key)

        // Flip lastSeenRev — a downgrade attempt the HMAC is meant to catch.
        let tampered = VaultHeader(
            version: original.version,
            kdf: original.kdf,
            verificationToken: original.verificationToken,
            lastSeenRev: 6
        )
        XCTAssertFalse(try VaultCrypto.verifyHeaderHMAC(header: tampered, hmacKey: key, expected: tag))

        // Flip verificationToken.
        let tamperedToken = VaultHeader(
            version: original.version,
            kdf: original.kdf,
            verificationToken: "evil",
            lastSeenRev: original.lastSeenRev
        )
        XCTAssertFalse(try VaultCrypto.verifyHeaderHMAC(header: tamperedToken, hmacKey: key, expected: tag))
    }

    func testVerifyHeaderHMACRejectsWrongKey() throws {
        let header = headerWithCheapKDF()
        let goodKey = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: header.kdf)
        let badKey = try VaultCrypto.deriveHeaderHMACKey(password: "wrong-pw", kdfParams: header.kdf)
        let tag = try VaultCrypto.computeHeaderHMAC(header: header, hmacKey: goodKey)
        XCTAssertFalse(try VaultCrypto.verifyHeaderHMAC(header: header, hmacKey: badKey, expected: tag))
    }

    func testVerifyHeaderHMACRejectsFlippedTag() throws {
        let header = headerWithCheapKDF()
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: header.kdf)
        var tag = try VaultCrypto.computeHeaderHMAC(header: header, hmacKey: key)
        // Flip a single bit in the tag.
        tag[0] ^= 0x01
        XCTAssertFalse(try VaultCrypto.verifyHeaderHMAC(header: header, hmacKey: key, expected: tag))
    }

    /// A header whose `headerHMAC` field is populated must still verify —
    /// because verification re-canonicalises (which clears the field).
    /// This is the realistic call shape TASK_3 will use: read the header
    /// off disk, pull the stored tag out, hand the (still-populated) header
    /// back into `verifyHeaderHMAC` with the tag as `expected`.
    func testVerifyHeaderHMACOnHeaderCarryingItsOwnTag() throws {
        let unsigned = headerWithCheapKDF()
        let key = try VaultCrypto.deriveHeaderHMACKey(password: "pw", kdfParams: unsigned.kdf)
        let tag = try VaultCrypto.computeHeaderHMAC(header: unsigned, hmacKey: key)

        let signed = VaultHeader(
            version: unsigned.version,
            kdf: unsigned.kdf,
            verificationToken: unsigned.verificationToken,
            lastSeenRev: unsigned.lastSeenRev,
            headerHMAC: tag.base64EncodedString()
        )
        XCTAssertTrue(try VaultCrypto.verifyHeaderHMAC(header: signed, hmacKey: key, expected: tag))
    }
}
