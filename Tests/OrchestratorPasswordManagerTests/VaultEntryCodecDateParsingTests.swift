import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Regression tests for the server-timestamp parse bug: the Go bridge
/// stamps `time.RFC3339Nano` (fractional seconds), which a plain
/// `ISO8601DateFormatter()` rejects. Before the fix, EVERY pulled entry's
/// created/modified dates failed to parse and fell back to `Date()` —
/// observed in the field as a vault full of entries "modified" at the
/// moment of the last pull.
final class VaultEntryCodecDateParsingTests: XCTestCase {
    func testParsesFractionalSecondsRFC3339Nano() {
        // Exact shape the Go server emits (nanosecond precision).
        let d = VaultEntryCodec.parseISODate("2026-08-27T12:25:50.073268557Z")
        XCTAssertNotNil(d)
        XCTAssertEqual(d!.timeIntervalSince1970, 1_787_833_550.073, accuracy: 0.01)
    }

    func testParsesWholeSecondISO8601() {
        // Locally-authored shape (ISO8601DateFormatter default output).
        let d = VaultEntryCodec.parseISODate("2026-08-27T12:25:50Z")
        XCTAssertNotNil(d)
        XCTAssertEqual(d!.timeIntervalSince1970, 1_787_833_550, accuracy: 0.001)
    }

    func testParsesMillisecondFraction() {
        let d = VaultEntryCodec.parseISODate("2026-08-27T12:25:50.500Z")
        XCTAssertNotNil(d)
        XCTAssertEqual(d!.timeIntervalSince1970, 1_787_833_550.5, accuracy: 0.001)
    }

    func testGarbageReturnsNil() {
        XCTAssertNil(VaultEntryCodec.parseISODate("not-a-date"))
        XCTAssertNil(VaultEntryCodec.parseISODate(""))
    }

    /// End-to-end through `decryptFromServer`: a wire entry carrying
    /// fractional-second timestamps must round-trip its real dates, not
    /// "now".
    func testDecryptFromServerKeepsServerDates() throws {
        let key = Data(repeating: 7, count: 32)
        let entry = PasswordEntry(title: "t", passwordSealed: VaultDatabase.encryptField("p", key: key))
        let wire0 = VaultEntryCodec.encryptForUpload(entry, fields: [], key: key)
        var wire = wire0
        wire.createdAt = "2026-08-27T12:25:50.073268557Z"
        wire.updatedAt = "2026-08-27T12:27:48.423265854Z"

        let decoded = try XCTUnwrap(VaultEntryCodec.decryptFromServer(wire, key: key))
        XCTAssertEqual(decoded.entry.createdAt.timeIntervalSince1970, 1_787_833_550.073, accuracy: 0.01)
        XCTAssertEqual(decoded.entry.modifiedAt.timeIntervalSince1970, 1_787_833_668.423, accuracy: 0.01)
        // Sanity: neither collapsed to "now".
        XCTAssertGreaterThan(abs(decoded.entry.createdAt.timeIntervalSinceNow), 60)
    }
}
