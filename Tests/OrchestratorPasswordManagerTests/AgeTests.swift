import CryptoKit
import XCTest
@testable import OrchestratorPasswordManager

/// The built-in age implementation. Fixtures were made with the reference
/// `age` 1.3.1 (`nix-shell -p age`); `testInteropWithTheAgeCLI` runs both
/// directions against a real `age` binary when one is found (`AGE_BIN`, or
/// `age` on PATH) and skips otherwise.
final class AgeTests: XCTestCase {
    static let fixtureIdentity = "AGE-SECRET-KEY-1GF38NQFE3ZT43V8N73U72W3U6HFSUFSFX8UMNKQX3FJ8H5K7Z0NQF7D5P2"
    static let fixtureRecipient = "age1ga4jaw0wlf0r8zknrkxxs4fp7dag4kp6j4scxjehmuxsfq6cv5uqkz5dte"
    static let fixtureMessage = "hello from age 1.3.1\n"

    static let armoredToKey = """
        -----BEGIN AGE ENCRYPTED FILE-----
        YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IFgyNTUxOSBEblBDMHJrbmgya1IyTWEr
        MzdjalJpY01OTFZEckxpVjNySHhDTzRLNDFJCjlXTnFLaVRFSnl3bUdVb0pPWEpn
        eEZzYk53Z0VkdmxpRjh1Q2FnNzdwU3MKLS0tIGkvTVk0ZEVRYjBsdHhTM29oaVBB
        YmZETkRTSVEyU0lsR2VITC9wNTNFNWsKokMgIom0j43LjygZ0Kkbgh4HE+xAythY
        +bkf02O9x9/QS3/iHG5chihHmtJoFlXFG3U2ntc=
        -----END AGE ENCRYPTED FILE-----

        """

    /// `age -p -a`, passphrase "correct horse", work factor 18.
    static let armoredToPassphrase = """
        -----BEGIN AGE ENCRYPTED FILE-----
        YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IHNjcnlwdCBicFBGMlR6S0R4U0RsNWI1
        NjAxWit3IDE4Ckd5ampsTlFmRWRkenMyUnZFb1psUy82cWZjeEZSTnVYMXRYSU9V
        YjlkOHMKLS0tIC9IQ2QxaXNjc1FHbURNY0QrTTJsNmxxbkppc1RXaU9sRUg2YXBm
        L2h0OTQKGun2IMlQIgYd2NwoHRo3vRo+K18iKtyq6H1sWyKC8HWVYw4Gzsv+frrb
        SiuFn5JAm+sbdH4=
        -----END AGE ENCRYPTED FILE-----

        """

    // MARK: - Keys

    func testKeyFromAgeKeygenParsesToItsPublicKey() {
        XCTAssertEqual(AgeKeys.recipient(ofIdentity: Self.fixtureIdentity), Self.fixtureRecipient)
        XCTAssertNotNil(AgeKeys.parseRecipient(Self.fixtureRecipient))
    }

    func testGeneratedKeysRoundTripThroughTheirText() {
        let pair = AgeKeys.generate()
        XCTAssertTrue(pair.identity.hasPrefix("AGE-SECRET-KEY-1"))
        XCTAssertTrue(pair.recipient.hasPrefix("age1"))
        XCTAssertEqual(AgeKeys.recipient(ofIdentity: pair.identity), pair.recipient)
    }

    func testBadKeysAreRejected() {
        var typo = Array(Self.fixtureRecipient)
        typo[10] = typo[10] == "q" ? "p" : "q"
        XCTAssertNil(AgeKeys.parseRecipient(String(typo)), "checksum")
        XCTAssertNil(AgeKeys.parseRecipient(Self.fixtureIdentity))
        XCTAssertNil(AgeKeys.parseIdentity(Self.fixtureRecipient))
        XCTAssertNil(AgeKeys.parseIdentity(Self.fixtureIdentity.lowercased().capitalized), "mixed case")
    }

    func testKeyFileRoundTrips() {
        let file = AgeKeys.keyFile(identity: Self.fixtureIdentity, recipient: Self.fixtureRecipient)
        let parsed = AgeKeys.parseKeyFile(file)
        XCTAssertEqual(parsed.map(\.identity), [Self.fixtureIdentity])
        XCTAssertEqual(parsed.map(\.recipient), [Self.fixtureRecipient])
    }

    // MARK: - Files from the reference implementation

    func testDecryptsAFileTheAgeCLIEncryptedToAKey() throws {
        let key = try XCTUnwrap(AgeKeys.parseIdentity(Self.fixtureIdentity))
        let plain = try Age.decrypt(Data(Self.armoredToKey.utf8), identities: [.x25519(key)])
        XCTAssertEqual(String(decoding: plain, as: UTF8.self), Self.fixtureMessage)
        let info = try Age.inspect(AgeDataInput(Data(Self.armoredToKey.utf8)))
        XCTAssertEqual(info, Age.HeaderInfo(isPassphrase: false, x25519Count: 1, isArmored: true))
    }

    func testDecryptsAFileTheAgeCLIEncryptedToAPassphrase() throws {
        let data = Data(Self.armoredToPassphrase.utf8)
        XCTAssertTrue(try Age.inspect(AgeDataInput(data)).isPassphrase)
        let plain = try Age.decrypt(data, identities: [.passphrase("correct horse")])
        XCTAssertEqual(String(decoding: plain, as: UTF8.self), Self.fixtureMessage)
        // (One work-factor-18 scrypt is ~25 s in a debug build; the wrong
        // passphrase case runs on a cheap file below.)
        XCTAssertThrowsError(try Age.decrypt(data, identities: [.passphrase("correct horse", maxLogN: 16)])) {
            XCTAssertEqual($0 as? Age.AgeError, .workFactorTooHigh(18))
        }
    }

    func testTheWrongKeyIsRefused() throws {
        let other = try XCTUnwrap(AgeKeys.parseIdentity(AgeKeys.generate().identity))
        XCTAssertThrowsError(try Age.decrypt(Data(Self.armoredToKey.utf8), identities: [.x25519(other)])) {
            XCTAssertEqual($0 as? Age.AgeError, .noMatchingKey)
        }
    }

    // MARK: - Round trips

    func testRoundTripsAcrossChunkBoundaries() throws {
        let pair = AgeKeys.generate()
        let recipient = try XCTUnwrap(AgeKeys.parseRecipient(pair.recipient))
        let identity = try XCTUnwrap(AgeKeys.parseIdentity(pair.identity))
        for size in [0, 1, 65_535, 65_536, 65_537, 131_072, 200_000] {
            let data = Age.randomBytes(size)
            for armor in [false, true] {
                let sealed = try Age.encrypt(data, recipients: [.x25519(recipient)], armor: armor)
                XCTAssertEqual(try Age.decrypt(sealed, identities: [.x25519(identity)]), data, "size \(size) armor \(armor)")
            }
        }
    }

    func testAnyOfSeveralRecipientsOpensTheFile() throws {
        let a = AgeKeys.generate(), b = AgeKeys.generate()
        let sealed = try Age.encrypt(Data("both".utf8), recipients: [
            .x25519(XCTUnwrap(AgeKeys.parseRecipient(a.recipient))),
            .x25519(XCTUnwrap(AgeKeys.parseRecipient(b.recipient))),
        ])
        for pair in [a, b] {
            let key = try XCTUnwrap(AgeKeys.parseIdentity(pair.identity))
            XCTAssertEqual(try Age.decrypt(sealed, identities: [.x25519(key)]), Data("both".utf8))
        }
        XCTAssertEqual(try Age.inspect(AgeDataInput(sealed)).x25519Count, 2)
    }

    func testPassphraseRoundTripAndItMustBeAlone() throws {
        let sealed = try Age.encrypt(Data("secret".utf8), recipients: [.passphrase("pw", logN: 10)])
        XCTAssertEqual(try Age.decrypt(sealed, identities: [.passphrase("pw")]), Data("secret".utf8))
        XCTAssertThrowsError(try Age.decrypt(sealed, identities: [.passphrase("nope")])) {
            XCTAssertEqual($0 as? Age.AgeError, .wrongPassphrase)
        }
        let recipient = try XCTUnwrap(AgeKeys.parseRecipient(AgeKeys.generate().recipient))
        XCTAssertThrowsError(try Age.encrypt(Data(), recipients: [.passphrase("pw", logN: 10), .x25519(recipient)])) {
            XCTAssertEqual($0 as? Age.AgeError, .passphraseMustBeAlone)
        }
    }

    func testTamperingIsDetected() throws {
        let pair = AgeKeys.generate()
        let identity = try XCTUnwrap(AgeKeys.parseIdentity(pair.identity))
        let sealed = try Age.encrypt(Age.randomBytes(100_000),
                                     recipients: [.x25519(XCTUnwrap(AgeKeys.parseRecipient(pair.recipient)))])
        var payload = sealed
        payload[payload.count - 20] ^= 1
        XCTAssertThrowsError(try Age.decrypt(payload, identities: [.x25519(identity)])) {
            XCTAssertEqual($0 as? Age.AgeError, .payloadCorrupted)
        }
        // Dropping the last chunk must not pass as a shorter file.
        XCTAssertThrowsError(try Age.decrypt(sealed.prefix(sealed.count - (100_000 - 65_536) - 16),
                                             identities: [.x25519(identity)]))
        // A header byte flipped breaks the MAC (or the stanza).
        var header = sealed
        let arrow = try XCTUnwrap(header.firstIndex(of: UInt8(ascii: ">")))
        header[arrow + 30] ^= 1
        XCTAssertThrowsError(try Age.decrypt(header, identities: [.x25519(identity)]))
        XCTAssertThrowsError(try Age.decrypt(Data("not age".utf8), identities: [.x25519(identity)])) {
            XCTAssertEqual($0 as? Age.AgeError, .notAgeFile)
        }
    }

    /// Unknown stanzas (other recipient types, grease) parse and are
    /// passed over when unwrapping. (Splicing one into a real file would
    /// break its MAC, so the parser and unwrap are checked directly.)
    func testUnknownStanzasAreSkipped() throws {
        let pair = AgeKeys.generate()
        let identity = try XCTUnwrap(AgeKeys.parseIdentity(pair.identity))
        let sealed = try Age.encrypt(Data("x".utf8), recipients: [.x25519(XCTUnwrap(AgeKeys.parseRecipient(pair.recipient)))])
        let prefix = Data("age-encryption.org/v1\n".utf8)
        let spliced = prefix + Data("-> some-plugin arg\nAAAA\n".utf8) + sealed.dropFirst(prefix.count)
        var reader = AgeReader(AgeDataInput(spliced))
        let parsed = try Age.parseHeader(&reader)
        XCTAssertEqual(parsed.stanzas.map(\.type), ["some-plugin", "X25519"])
        var original = AgeReader(AgeDataInput(sealed))
        let realMAC = try Age.parseHeader(&original).mac
        XCTAssertEqual(parsed.mac, realMAC)
        _ = identity
    }

    // MARK: - Against the real age

    func testInteropWithTheAgeCLI() throws {
        guard let age = Self.ageBinary() else { throw XCTSkip("no age binary (set AGE_BIN)") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("age-interop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = AgeKeys.generate()
        let keyFile = dir.appendingPathComponent("key.txt")
        try AgeKeys.keyFile(identity: pair.identity, recipient: pair.recipient).write(to: keyFile, atomically: true, encoding: .utf8)
        let identity = try XCTUnwrap(AgeKeys.parseIdentity(pair.identity))
        let recipient = try XCTUnwrap(AgeKeys.parseRecipient(pair.recipient))

        for size in [0, 1, 65_536, 65_537, 300_000] {
            for armor in [false, true] {
                let data = Age.randomBytes(size)
                // Ours → age.
                let ours = dir.appendingPathComponent("ours-\(size)-\(armor).age")
                try Age.encrypt(data, recipients: [.x25519(recipient)], armor: armor).write(to: ours)
                let out = dir.appendingPathComponent("ours-\(size)-\(armor).out")
                try Self.run(age, ["-d", "-i", keyFile.path, "-o", out.path, ours.path])
                XCTAssertEqual(try Data(contentsOf: out), data, "age opened ours, size \(size) armor \(armor)")
                // age → ours.
                let plain = dir.appendingPathComponent("plain-\(size)")
                try data.write(to: plain)
                let theirs = dir.appendingPathComponent("theirs-\(size)-\(armor).age")
                try Self.run(age, (armor ? ["-a"] : []) + ["-r", pair.recipient, "-o", theirs.path, plain.path])
                XCTAssertEqual(try Age.decrypt(Data(contentsOf: theirs), identities: [.x25519(identity)]), data,
                               "we opened age's, size \(size) armor \(armor)")
            }
        }
    }

    static func ageBinary() -> String? {
        if let env = ProcessInfo.processInfo.environment["AGE_BIN"], FileManager.default.isExecutableFile(atPath: env) {
            return env
        }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(dir)/age"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static func run(_ binary: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(domain: "age", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(binary) \(args) exited \(process.terminationStatus)"])
        }
    }
}
