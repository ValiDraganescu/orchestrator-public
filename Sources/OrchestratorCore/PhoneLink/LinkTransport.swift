import CryptoKit
import Foundation
import Network

/// How the link's bytes travel: TLS 1.2 with a pre-shared key per paired
/// device over TCP on the local network, advertised with Bonjour. Each
/// message is a 4-byte big-endian length followed by one JSON
/// `LinkEnvelope` (`LinkFrame`); after `meta/kex` the body is sealed
/// (`LinkKeyExchange.swift`).
///
/// No certificates: the pairing QR hands the phone a random 32-byte secret,
/// and both TLS keys (`LinkSecret.psk`) and the hello proof
/// (`LinkSecret.helloProof`) derive from it. Anyone without a paired secret
/// can't finish the handshake. (WebSocket on top of TLS-PSK doesn't connect
/// in Network.framework, hence the plain framing. TLS 1.3 with an external
/// PSK doesn't handshake there either, so forward secrecy comes from
/// `ECDHE_PSK` when both sides offer it and from `meta/kex` above TLS.)
public enum LinkTransport {
    /// Bonjour type the Mac advertises. The service name is the Mac's link
    /// id (`LinkPairingCode.macID`), so the phone connects by name without
    /// browsing.
    public static let serviceType = "_orclink._tcp"
    public static let maxFrameBytes = 16 * 1024 * 1024

    /// `keys` are `(device id, pairing secret)`: one for the phone's side,
    /// one per paired device on the Mac's listener.
    public static func parameters(keys: [(identity: String, secret: Data)]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        for key in keys {
            sec_protocol_options_add_pre_shared_key(sec, dispatchData(LinkSecret.psk(from: key.secret)),
                                                    dispatchData(Data(key.identity.utf8)))
        }
        // ECDHE_PSK first (ephemeral X25519 mixed with the PSK), plain PSK
        // for a peer from before it: either order of updating still connects.
        for raw in [UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256), UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)] {
            if let suite = tls_ciphersuite_t(rawValue: raw) {
                sec_protocol_options_append_tls_ciphersuite(sec, suite)
            }
        }
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 8
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = false
        return params
    }

    private static func dispatchData(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }
}

/// The per-device secret from the pairing QR and what derives from it.
public enum LinkSecret {
    public static func generate() -> Data {
        Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) })
    }

    /// The TLS pre-shared key.
    static func psk(from secret: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("orchestrator-link-psk-v1".utf8),
                                             using: SymmetricKey(data: secret)))
    }

    /// Hex HMAC binding the hello to one device id.
    public static func helloProof(secret: Data, deviceID: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("orchestrator-link-hello-v1|\(deviceID)".utf8),
                                                  using: SymmetricKey(data: secret))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

/// What the Mac's pairing QR carries (JSON). Everything the phone needs:
/// which Mac, who it is, its secret, and where to look when Bonjour can't
/// resolve the Mac (`port` + `hosts`).
public struct LinkPairingCode: Codable, Equatable, Sendable {
    public var v: Int
    public var macID: String
    public var macName: String
    public var deviceID: String
    /// Base64 of the 32-byte pairing secret.
    public var secret: String
    public var port: UInt16?
    public var hosts: [String]

    public init(macID: String, macName: String, deviceID: String, secret: Data, port: UInt16?, hosts: [String]) {
        self.v = 1
        self.macID = macID
        self.macName = macName
        self.deviceID = deviceID
        self.secret = secret.base64EncodedString()
        self.port = port
        self.hosts = hosts
    }

    public enum CodingKeys: String, CodingKey {
        case v, secret, port, hosts
        case macID = "mac_id"
        case macName = "mac_name"
        case deviceID = "device_id"
    }

    public var secretData: Data? { Data(base64Encoded: secret) }

    public func qrString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    public static func parse(_ text: String) -> LinkPairingCode? {
        guard let code = try? JSONDecoder().decode(LinkPairingCode.self, from: Data(text.utf8)),
              code.v == 1, let secret = code.secretData, secret.count == 32 else { return nil }
        return code
    }
}

/// Length-prefixed framing over the TLS byte stream.
public enum LinkFrame {
    public static func encode(_ envelope: LinkEnvelope) throws -> Data {
        frame(try JSONEncoder().encode(envelope))
    }

    /// Length prefix + `body` (a JSON envelope, or one sealed by `LinkFrameCipher`).
    public static func frame(_ body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }

    /// Accumulates received bytes and yields whole message bodies.
    public struct Reader {
        private var buffer = Data()
        public init() {}

        public enum ReadError: Error { case frameTooLarge(Int) }

        public mutating func append(_ data: Data) throws -> [Data] {
            buffer.append(data)
            var out: [Data] = []
            while buffer.count >= 4 {
                let length = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard length <= LinkTransport.maxFrameBytes + LinkFrameCipher.overhead else { throw ReadError.frameTooLarge(length) }
                guard buffer.count >= 4 + length else { break }
                out.append(Data(buffer.dropFirst(4).prefix(length)))
                buffer = Data(buffer.dropFirst(4 + length))
            }
            return out
        }
    }
}
