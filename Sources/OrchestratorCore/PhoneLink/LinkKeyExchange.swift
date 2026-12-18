import CryptoKit
import Foundation

// The link's forward-secret session layer (see CLAUDE.md here, Transport).
// Linked into the iOS target by file reference (`OrchestratoriOS/project.yml`),
// so keep this file platform-agnostic and free of other module imports.
//
// Inside the TLS-PSK tunnel, the phone's first request is `meta/kex`: an
// ephemeral X-Wing (ML-KEM-768 + X25519) public key. The Mac encapsulates to
// it and answers with the ciphertext and a proof (HMAC over the transcript
// with a key derived from the pairing secret). Both sides then derive one
// ChaCha20-Poly1305 key per direction from the KEM shared secret, salted with
// the secret-derived key and bound to the transcript, and every later frame
// is sealed with a counter nonce. A leaked pairing secret alone no longer
// opens recorded sessions: the KEM keys never leave memory.

/// How a connection's frames are protected beyond TLS-PSK.
public enum LinkSecurity: String, Codable, Equatable, Sendable {
    /// `meta/kex` ran: frames sealed with keys from an ephemeral hybrid KEM.
    case forwardSecret = "forward_secret"
    /// The other side predates `meta/kex`: TLS-PSK only (keys from the
    /// pairing secret, plus ECDHE when both sides offer `ECDHE_PSK`).
    case legacy
}

/// `meta/kex` (phone → Mac), the first request on a connection. Plaintext
/// inside TLS.
public struct LinkKexRequest: Codable, Equatable, Sendable {
    public var v: Int
    public var suite: String
    public var deviceID: String
    /// Base64, 32 random bytes.
    public var nonce: String
    /// Base64 of the ephemeral X-Wing public key.
    public var publicKey: String

    public enum CodingKeys: String, CodingKey {
        case v, suite, nonce
        case deviceID = "device_id"
        case publicKey = "public_key"
    }
}

/// The Mac's answer to `meta/kex`. The last plaintext frame Mac → phone.
public struct LinkKexResult: Codable, Equatable, Sendable {
    public var v: Int
    public var suite: String
    /// Base64, 32 random bytes.
    public var nonce: String
    /// Base64 of the X-Wing encapsulation to the phone's key.
    public var ciphertext: String
    /// Base64 HMAC-SHA256 over "mac" + transcript hash, keyed from the
    /// pairing secret: the Mac holds this device's secret.
    public var proof: String
}

public enum LinkKex {
    public static let version = 1
    public static let suite = "xwing-mlkem768-x25519/hkdf-sha256/chacha20-poly1305"
    static let label = "orchestrator-link-kex-v1"

    /// The phone's half: the ephemeral key it offers and what it needs to
    /// check the Mac's answer.
    public struct Initiator: Sendable {
        public let request: LinkKexRequest
        private let privateKey: XWingMLKEM768X25519.PrivateKey
        private let nonce: Data
        private let secret: Data

        public init(deviceID: String, secret: Data) throws {
            privateKey = try XWingMLKEM768X25519.PrivateKey.generate()
            nonce = LinkKex.randomBytes(32)
            self.secret = secret
            request = LinkKexRequest(v: LinkKex.version, suite: LinkKex.suite, deviceID: deviceID,
                                     nonce: nonce.base64EncodedString(),
                                     publicKey: privateKey.publicKey.rawRepresentation.base64EncodedString())
        }

        /// Check the Mac's proof and derive the session cipher. Throws
        /// `LinkError` (`kex_invalid` / `kex_proof`) — never fall back to
        /// legacy after this fails: only a holder of the secret answers.
        public func finish(_ result: LinkKexResult) throws -> LinkFrameCipher {
            guard result.v == LinkKex.version, result.suite == LinkKex.suite,
                  let serverNonce = Data(base64Encoded: result.nonce), serverNonce.count == 32,
                  let ciphertext = Data(base64Encoded: result.ciphertext),
                  let proof = Data(base64Encoded: result.proof) else {
                throw LinkError(code: "kex_invalid", message: "The Mac's key exchange answer couldn't be read.")
            }
            let shared: SymmetricKey
            do { shared = try privateKey.decapsulate(ciphertext) } catch {
                throw LinkError(code: "kex_invalid", message: "The Mac's key exchange answer couldn't be read.")
            }
            let transcript = LinkKex.transcript(request: request, clientNonce: nonce,
                                                clientPublicKey: privateKey.publicKey.rawRepresentation,
                                                serverNonce: serverNonce, ciphertext: ciphertext)
            let auth = LinkKex.authKey(secret)
            guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: LinkKex.proofMessage(transcript),
                                                         using: auth) else {
                throw LinkError(code: "kex_proof", message: "The Mac didn't prove it holds this iPhone's pairing. Pair again if this keeps happening.")
            }
            let keys = LinkKex.sessionKeys(shared: shared, auth: auth, transcript: transcript)
            return LinkFrameCipher(sendKey: keys.clientToServer, receiveKey: keys.serverToClient)
        }
    }

    /// The Mac's half: encapsulate to the phone's key, prove the secret,
    /// derive the session cipher. Throws `LinkError` on a malformed request.
    public static func respond(to request: LinkKexRequest, secret: Data) throws -> (LinkKexResult, LinkFrameCipher) {
        guard request.v == version, request.suite == suite,
              let clientNonce = Data(base64Encoded: request.nonce), clientNonce.count == 32,
              let publicKeyData = Data(base64Encoded: request.publicKey),
              let publicKey = try? XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKeyData) else {
            throw LinkError(code: "kex_unsupported", message: "Key exchange \(request.suite) v\(request.v) isn't supported.")
        }
        let encapsulation = try publicKey.encapsulate()
        let serverNonce = randomBytes(32)
        let transcript = transcript(request: request, clientNonce: clientNonce, clientPublicKey: publicKeyData,
                                    serverNonce: serverNonce, ciphertext: encapsulation.encapsulated)
        let auth = authKey(secret)
        let proof = Data(HMAC<SHA256>.authenticationCode(for: proofMessage(transcript), using: auth))
        let keys = sessionKeys(shared: encapsulation.sharedSecret, auth: auth, transcript: transcript)
        let result = LinkKexResult(v: version, suite: suite, nonce: serverNonce.base64EncodedString(),
                                   ciphertext: encapsulation.encapsulated.base64EncodedString(),
                                   proof: proof.base64EncodedString())
        return (result, LinkFrameCipher(sendKey: keys.serverToClient, receiveKey: keys.clientToServer))
    }

    // MARK: - Key schedule

    /// Secret-derived key for the proof and the session-key salt. Distinct
    /// from the TLS PSK and the hello proof (different HKDF info).
    static func authKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
                               info: Data("\(label) auth".utf8), outputByteCount: 32)
    }

    /// SHA-256 over every field both sides saw, each length-prefixed.
    static func transcript(request: LinkKexRequest, clientNonce: Data, clientPublicKey: Data,
                           serverNonce: Data, ciphertext: Data) -> Data {
        var hash = SHA256()
        for part in [Data(label.utf8), Data(request.suite.utf8), Data(request.deviceID.utf8),
                     clientNonce, clientPublicKey, serverNonce, ciphertext] {
            var length = UInt32(part.count).bigEndian
            hash.update(data: Data(bytes: &length, count: 4))
            hash.update(data: part)
        }
        return Data(hash.finalize())
    }

    static func proofMessage(_ transcript: Data) -> Data {
        Data("mac".utf8) + transcript
    }

    /// HKDF(ikm: KEM shared secret, salt: secret-derived key, info: label +
    /// transcript) → 64 bytes: phone → Mac key, then Mac → phone key.
    static func sessionKeys(shared: SymmetricKey, auth: SymmetricKey,
                            transcript: Data) -> (clientToServer: SymmetricKey, serverToClient: SymmetricKey) {
        let salt = auth.withUnsafeBytes { Data($0) }
        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: shared, salt: salt,
                                         info: Data("\(label) keys".utf8) + transcript, outputByteCount: 64)
        let bytes = okm.withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: bytes.prefix(32)), SymmetricKey(data: bytes.suffix(32)))
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

/// Seals and opens frame bodies after `meta/kex`: ChaCha20-Poly1305, one key
/// per direction, nonce = 4 zero bytes + the 8-byte big-endian count of
/// frames sent in that direction. Nonces are implicit, so a replayed,
/// dropped or reordered frame fails to open and the connection closes.
/// Not thread-safe: `LinkPeer` calls it under its lock.
public final class LinkFrameCipher: @unchecked Sendable {
    public static let overhead = 16
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    public enum CipherError: Error { case exhausted, unreadable }

    /// ciphertext ‖ tag.
    public func seal(_ plaintext: Data) throws -> Data {
        guard sent < .max else { throw CipherError.exhausted }
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        var sealed = Data(capacity: plaintext.count + Self.overhead)
        sealed.append(box.ciphertext)
        sealed.append(box.tag)
        return sealed
    }

    public func open(_ sealed: Data) throws -> Data {
        guard received < .max, sealed.count >= Self.overhead else { throw CipherError.unreadable }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(received),
                                           ciphertext: sealed.dropLast(Self.overhead),
                                           tag: sealed.suffix(Self.overhead))
        let plaintext = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return plaintext
    }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        var big = counter.bigEndian
        bytes.append(Data(bytes: &big, count: 8))
        return try ChaChaPoly.Nonce(data: bytes)
    }
}
