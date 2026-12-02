import XCTest
@testable import OrchestratorCore

final class LinkWireTests: XCTestCase {
    func testFramesSplitAcrossReadsReassemble() throws {
        let a = LinkEnvelope(stream: "vault", type: "list", id: "1", payload: .object(["since_rev": .int(4)]))
        let b = LinkEnvelope(stream: "meta", type: "hello", id: "2")
        var bytes = try LinkFrame.encode(a)
        bytes.append(try LinkFrame.encode(b))

        var reader = LinkFrame.Reader()
        var bodies: [Data] = []
        // Feed one byte at a time: every boundary is a partial read.
        for byte in bytes { bodies += try reader.append(Data([byte])) }
        let decoded = try bodies.map { try JSONDecoder().decode(LinkEnvelope.self, from: $0) }
        XCTAssertEqual(decoded, [a, b])
    }

    func testAnOversizedFrameIsRefused() {
        var reader = LinkFrame.Reader()
        var length = UInt32(LinkTransport.maxFrameBytes + 1).bigEndian
        XCTAssertThrowsError(try reader.append(Data(bytes: &length, count: 4)))
    }

    func testEnvelopeUsesSnakeCaseReplyTo() throws {
        let env = LinkEnvelope(stream: "vault", type: "list.result", id: "x", replyTo: "y")
        let json = String(decoding: try JSONEncoder().encode(env), as: UTF8.self)
        XCTAssertTrue(json.contains("\"reply_to\":\"y\""), json)
    }

    func testPairingCodeRoundTripsThroughTheQRString() throws {
        let secret = LinkSecret.generate()
        let code = LinkPairingCode(macID: "mac", macName: "Studio", deviceID: "dev", secret: secret,
                                   port: 51234, hosts: ["192.168.1.20"])
        let parsed = try XCTUnwrap(LinkPairingCode.parse(code.qrString()))
        XCTAssertEqual(parsed, code)
        XCTAssertEqual(parsed.secretData, secret)
    }

    func testAnythingElseIsNotAPairingCode() {
        XCTAssertNil(LinkPairingCode.parse("{\"v\":1,\"url\":\"wss://bridge\",\"code\":\"abc\"}"))
        XCTAssertNil(LinkPairingCode.parse("hello"))
    }

    func testHelloProofIsBoundToTheDeviceIDAndSecret() {
        let secret = LinkSecret.generate()
        let proof = LinkSecret.helloProof(secret: secret, deviceID: "a")
        XCTAssertEqual(proof, LinkSecret.helloProof(secret: secret, deviceID: "a"))
        XCTAssertNotEqual(proof, LinkSecret.helloProof(secret: secret, deviceID: "b"))
        XCTAssertNotEqual(proof, LinkSecret.helloProof(secret: LinkSecret.generate(), deviceID: "a"))
    }

    func testVaultEventsRoundTrip() {
        for event in [VaultEvent.entryUpdated(id: "a", rev: 3), .entryDeleted(id: "b", rev: 4), .saltUpdated(rev: 5)] {
            XCTAssertEqual(VaultEvent.decode(event.payload), event)
        }
        XCTAssertEqual(VaultEvent.decode(.object(["kind": .string("attachment_created")])), .unknown(kind: "attachment_created"))
    }

    func testUnconfirmedPairingsExpire() {
        let now = Date()
        let fresh = PairedDevice(id: "a", name: "n", secret: "", pairedAt: now.addingTimeInterval(-60), confirmedAt: nil, lastSeenAt: nil)
        let stale = PairedDevice(id: "b", name: "n", secret: "", pairedAt: now.addingTimeInterval(-3600), confirmedAt: nil, lastSeenAt: nil)
        let confirmed = PairedDevice(id: "c", name: "n", secret: "", pairedAt: now.addingTimeInterval(-86400 * 30),
                                     confirmedAt: now.addingTimeInterval(-86400 * 30), lastSeenAt: nil)
        XCTAssertEqual(PhoneLinkDevices.pruned([fresh, stale, confirmed], now: now).map(\.id), ["a", "c"])
    }
}
