import XCTest
@testable import OrchestratorPasswordManager

/// Round-trip behaviour for `VaultHeader.lastSeenRev` (PRD_20 TASK_1).
/// Verified here at the unit level because the field is read by the merge
/// layer (PRD_20 TASK_2) — a regression in the encoder/decoder would
/// silently lose the high-water rev between unlocks.
final class VaultHeaderLastSeenRevTests: XCTestCase {
    /// AC: a fresh header writes `lastSeenRev` as JSON null (not omitted).
    /// The merge layer relies on the field being present so a TASK_3
    /// `since_rev` filter can read it without a schema-version guard.
    func testFreshHeaderSerialisesLastSeenRevAsExplicitNull() throws {
        let header = VaultHeader()
        let data = try header.serialize()
        let json = json(fromPaddedHeaderData: data)
        XCTAssertTrue(
            json.contains("\"lastSeenRev\":null"),
            "lastSeenRev must appear in the JSON as null; got: \(json)"
        )
    }

    /// AC: a populated lastSeenRev round-trips through serialise → parse.
    func testPopulatedLastSeenRevRoundTrips() throws {
        let original = VaultHeader(lastSeenRev: 42)
        let data = try original.serialize()
        let parsed = try VaultHeader.parse(from: data)
        XCTAssertEqual(parsed.lastSeenRev, 42)
    }

    /// AC: a legacy header that still carries `remoteETag` and `lastSync`
    /// (pre-PRD_22 shape) decodes cleanly — those fields are silently
    /// dropped — and re-serialises without them.
    func testLegacyHeaderWithRemoteETagAndLastSyncDecodesAndStripsThem() throws {
        let legacyJSON = """
        {
          "version": 2,
          "kdf": {
            "algorithm": "argon2id",
            "salt": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            "iterations": 3,
            "memory": 65536,
            "parallelism": 4
          },
          "verificationToken": "ZmFrZS10b2tlbg==",
          "remoteETag": "abc-123",
          "lastSync": "2026-04-30T12:00:00Z"
        }
        """
        let data = Data(legacyJSON.utf8) + Data(repeating: 0, count: VaultHeader.headerSize - legacyJSON.utf8.count)
        let parsed = try VaultHeader.parse(from: data)
        XCTAssertEqual(parsed.version, 2)
        XCTAssertEqual(parsed.verificationToken, "ZmFrZS10b2tlbg==")
        XCTAssertNil(parsed.lastSeenRev)

        let reSerialised = try parsed.serialize()
        let json = json(fromPaddedHeaderData: reSerialised)
        XCTAssertFalse(json.contains("remoteETag"), "remoteETag must not be re-emitted")
        XCTAssertFalse(json.contains("lastSync"), "lastSync must not be re-emitted")
        XCTAssertTrue(json.contains("\"lastSeenRev\":null"))
    }

    /// Helper: strip the null-padding tail and return the JSON prefix.
    private func json(fromPaddedHeaderData data: Data) -> String {
        let bytes = [UInt8](data)
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        return String(bytes: bytes[..<end], encoding: .utf8) ?? ""
    }
}
