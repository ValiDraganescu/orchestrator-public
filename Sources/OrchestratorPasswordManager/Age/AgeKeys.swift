import CryptoKit
import Foundation

/// age X25519 keys in their text forms: a recipient (public key) is
/// `age1…`, an identity (secret key) `AGE-SECRET-KEY-1…`, both bech32.
/// The same strings `age-keygen` prints, so keys move freely between this
/// app and the `age` / `rage` command-line tools.
public enum AgeKeys {
    public struct KeyPair: Sendable {
        /// `AGE-SECRET-KEY-1…`
        public let identity: String
        /// `age1…`
        public let recipient: String
    }

    /// A fresh key pair.
    public static func generate() -> KeyPair {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return KeyPair(identity: identityString(key), recipient: recipientString(key.publicKey))
    }

    static func identityString(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        Bech32.encode(hrp: "age-secret-key-", data: key.rawRepresentation).uppercased()
    }

    static func recipientString(_ key: Curve25519.KeyAgreement.PublicKey) -> String {
        Bech32.encode(hrp: "age", data: key.rawRepresentation)
    }

    /// Parse `AGE-SECRET-KEY-1…`; nil when it isn't one.
    public static func parseIdentity(_ text: String) -> Curve25519.KeyAgreement.PrivateKey? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("AGE-SECRET-KEY-1"), let (hrp, data) = Bech32.decode(s),
              hrp == "age-secret-key-", data.count == 32 else { return nil }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    /// Parse `age1…`; nil when it isn't one.
    public static func parseRecipient(_ text: String) -> Curve25519.KeyAgreement.PublicKey? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("age1"), let (hrp, data) = Bech32.decode(s), hrp == "age", data.count == 32 else { return nil }
        return try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data)
    }

    /// The public key of an identity string.
    public static func recipient(ofIdentity text: String) -> String? {
        parseIdentity(text).map { recipientString($0.publicKey) }
    }

    /// The identities in an `age-keygen` key file (comment lines and blank
    /// lines skipped), as (identity, recipient) pairs.
    public static func parseKeyFile(_ text: String) -> [KeyPair] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.hasPrefix("#"), let key = parseIdentity(s) else { return nil }
            return KeyPair(identity: identityString(key), recipient: recipientString(key.publicKey))
        }
    }

    /// The `age-keygen` file format for one key pair.
    public static func keyFile(identity: String, recipient: String, created: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter().string(from: created)
        return "# created: \(stamp)\n# public key: \(recipient)\n\(identity)\n"
    }
}
