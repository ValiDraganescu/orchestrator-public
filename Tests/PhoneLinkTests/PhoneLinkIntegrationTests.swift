import XCTest
@testable import OrchestratorCore

/// A real hub and a real client over loopback: TLS-PSK handshake, hello,
/// vault verbs and events both ways, alarms Mac → phone, a stranger
/// refused. No Bonjour (the client dials the QR's host + port).
@MainActor
final class PhoneLinkIntegrationTests: XCTestCase {
    private var dir: URL!
    private var hub: PhoneLinkHub!
    private var saved: DeviceBox!

    final class DeviceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var devices: [PairedDevice] = []
        var value: [PairedDevice] {
            get { lock.lock(); defer { lock.unlock() }; return devices }
            set { lock.lock(); devices = newValue; lock.unlock() }
        }
    }

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let box = DeviceBox()
        saved = box
        hub = PhoneLinkHub(store: try VaultHubStore(at: dir.appendingPathComponent("phone-link.sqlite")),
                           registry: .init(load: { box.value }, save: { box.value = $0 }),
                           macID: "mac-test", advertise: false, port: nil)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func pairedClient(_ code: LinkPairingCode) -> (LinkClient, LinkClient.Config) {
        var config = LinkClient.Config(pairing: code, deviceName: "Test iPhone")!
        config.useBonjour = false
        config.hosts = ["127.0.0.1"]
        return (LinkClient(attemptTimeout: 5), config)
    }

    func testAPairedPhoneSaysHelloAndSyncsTheVaultBothWays() async throws {
        let code = try await XCTUnwrapAsync(await hub.beginPairing())
        XCTAssertEqual(hub.pendingPairing?.code, code)
        let (client, config) = pairedClient(code)
        await client.connect(config)
        let online = await client.waitUntilOnline(timeout: 10)
        XCTAssertTrue(online)

        // The hello confirmed the pairing and named the device.
        XCTAssertNil(hub.pendingPairing)
        XCTAssertEqual(saved.value.first?.name, "Test iPhone")
        XCTAssertNotNil(saved.value.first?.confirmedAt)
        XCTAssertEqual(hub.connectedDeviceIDs, [code.deviceID])
        XCTAssertTrue(hub.hasConnectedPhone)

        // Mac seeds the salt + an entry in-process; the phone hears about it.
        var phoneEvents = client.vaultEvents.makeAsyncIterator()
        _ = try await hub.vaultChannel.setSalt("c2FsdA==", baseRev: 10)
        _ = try await hub.vaultChannel.vaultUpsert(VaultHubStoreTests.entry("from-mac"))
        let first = await phoneEvents.next()
        XCTAssertEqual(first, .saltUpdated(rev: 11))
        let second = await phoneEvents.next()
        XCTAssertEqual(second, .entryUpdated(id: "from-mac", rev: 12))

        let salt = try await client.getSalt()
        XCTAssertEqual(salt.salt, "c2FsdA==")
        let listed = try await client.vaultList(sinceRev: nil)
        XCTAssertEqual(listed.entries.map(\.id), ["from-mac"])

        // The phone writes; the Mac's own vault hears about it.
        var macEvents = hub.vaultChannel.vaultEvents.makeAsyncIterator()
        let up = try await client.vaultUpsert(VaultHubStoreTests.entry("from-phone"))
        let macEvent = await macEvents.next()
        XCTAssertEqual(macEvent, .entryUpdated(id: "from-phone", rev: up.rev))
        let del = try await client.vaultDelete(id: "from-mac")
        let macDelete = await macEvents.next()
        XCTAssertEqual(macDelete, .entryDeleted(id: "from-mac", rev: del.rev))

        let mac = try await hub.vaultChannel.vaultList(sinceRev: 12)
        XCTAssertEqual(Set(mac.entries.map(\.id)), ["from-phone", "from-mac"])

        await client.disconnect()
    }

    func testTheMacPushesAlarmsToAConnectedPhone() async throws {
        let code = try await XCTUnwrapAsync(await hub.beginPairing())
        let (client, config) = pairedClient(code)
        await client.setRequestHandler { env in
            guard env.stream == LinkStream.alarm, env.type == AlarmVerb.apply,
                  let state = try env.payload?.decode(AlarmStatePayload.self) else {
                throw LinkError(code: "unknown_verb", message: env.type)
            }
            return try LinkJSON.encode(AlarmApplyResult(scheduled: state.alarms.map(\.id), failed: [],
                                                        authorization: "authorized", deviceName: "Test iPhone",
                                                        revision: state.revision))
        }
        await client.connect(config)
        let online = await client.waitUntilOnline(timeout: 10)
        XCTAssertTrue(online)

        let alarm = PhoneAlarm(id: UUID().uuidString.lowercased(), title: "Dentist", fireAt: "2030-01-01T09:00:00Z")
        let results = await hub.pushAlarms(AlarmStatePayload(alarms: [alarm], revision: 7))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.scheduled, [alarm.id])
        XCTAssertEqual(results.first?.revision, 7)
        await client.disconnect()
    }

    func testADeviceWithTheWrongSecretNeverGetsIn() async throws {
        let code = try await XCTUnwrapAsync(await hub.beginPairing())
        var (client, config) = pairedClient(code)
        config.secret = LinkSecret.generate()
        client = LinkClient(attemptTimeout: 2)
        await client.connect(config)
        let online = await client.waitUntilOnline(timeout: 4)
        XCTAssertFalse(online)
        XCTAssertTrue(hub.connectedDeviceIDs.isEmpty)
        XCTAssertNil(saved.value.first?.confirmedAt)
        await client.disconnect()
    }

    func testForgettingADeviceDisconnectsIt() async throws {
        let code = try await XCTUnwrapAsync(await hub.beginPairing())
        let (client, config) = pairedClient(code)
        await client.connect(config)
        let online = await client.waitUntilOnline(timeout: 10)
        XCTAssertTrue(online)

        hub.forget(code.deviceID)
        XCTAssertTrue(saved.value.isEmpty)
        for _ in 0..<50 where await client.connected {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let still = await client.connected
        XCTAssertFalse(still)
        await client.disconnect()
    }

    func testCancellingTheQRDropsTheUnfinishedPairing() async throws {
        _ = try await XCTUnwrapAsync(await hub.beginPairing())
        XCTAssertEqual(saved.value.count, 1)
        hub.cancelPairing()
        XCTAssertTrue(saved.value.isEmpty)
        XCTAssertNil(hub.pendingPairing)
    }
}

func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let v = try await value()
    return try XCTUnwrap(v, file: file, line: line)
}
