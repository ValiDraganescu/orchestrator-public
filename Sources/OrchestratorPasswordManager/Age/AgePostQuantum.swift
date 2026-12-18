import CryptoKit
import Foundation

/// age 1.3's hybrid post-quantum recipient type, `mlkem768x25519`
/// (C2SP age spec, "The MLKEM768-X25519 (i.e. X-Wing) hybrid post-quantum
/// recipient type"): the file key is sealed with HPKE SealBase, KEM
/// MLKEM768-X25519 (X-Wing, CryptoKit's `XWingMLKEM768X25519`), KDF
/// HKDF-SHA256, AEAD ChaCha20-Poly1305, info `age-encryption.org/mlkem768x25519`,
/// empty aad. The stanza is `-> mlkem768x25519 <base64 enc (1120 bytes)>`
/// with the 32-byte HPKE ciphertext as its body. Keys: the identity is the
/// 32-byte X-Wing seed (`AGE-SECRET-KEY-PQ-1…`), the recipient the
/// 1216-byte X-Wing public key (`age1pq1…`).
extension Age {
    static let pqStanzaType = "mlkem768x25519"
    static let pqInfo = Data("age-encryption.org/mlkem768x25519".utf8)
    static let pqSuite = HPKE.Ciphersuite(kem: .XWingMLKEM768X25519, kdf: .HKDF_SHA256, aead: .chaChaPoly)
    static let pqEncapsulatedKeySize = 1120

    static func wrapPostQuantum(fileKey: Data, for publicKey: XWingMLKEM768X25519.PublicKey) throws -> Stanza {
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: pqSuite, info: pqInfo)
        let body = try sender.seal(fileKey)
        return Stanza(type: pqStanzaType, args: [rawBase64(sender.encapsulatedKey)], body: body)
    }

    /// The file key, or nil when this stanza isn't for `privateKey` (X-Wing
    /// rejects implicitly: a wrong key only shows when the seal won't open).
    /// Throws on a malformed stanza, as age does.
    static func unwrapPostQuantum(_ stanza: Stanza, with privateKey: XWingMLKEM768X25519.PrivateKey) throws -> Data? {
        guard stanza.args.count == 1, let enc = decodeRawBase64(stanza.args[0]), enc.count == pqEncapsulatedKeySize,
              stanza.body.count == 32 else { throw AgeError.malformedHeader("bad mlkem768x25519 stanza") }
        guard var recipient = try? HPKE.Recipient(privateKey: privateKey, ciphersuite: pqSuite,
                                                   info: pqInfo, encapsulatedKey: enc) else {
            throw AgeError.malformedHeader("bad mlkem768x25519 stanza")
        }
        guard let fileKey = try? recipient.open(stanza.body), fileKey.count == 16 else { return nil }
        return fileKey
    }
}
