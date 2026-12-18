import CryptoKit
import Foundation

/// age keys in their text forms, all bech32: X25519 (classic) keys are
/// `age1…` (recipient, public) and `AGE-SECRET-KEY-1…` (identity, secret);
/// post-quantum ML-KEM-768 + X25519 keys (age 1.3, `age-keygen -pq`) are
/// `age1pq1…` (the 1216-byte X-Wing public key) and `AGE-SECRET-KEY-PQ-1…`
/// (the 32-byte X-Wing seed). The same strings `age-keygen` prints, so keys
/// move freely between this app and the `age` command-line tools.
public enum AgeKeys {
    public struct KeyPair: Sendable {
        /// `AGE-SECRET-KEY-1…` or `AGE-SECRET-KEY-PQ-1…`
        public let identity: String
        /// `age1…` or `age1pq1…`
        public let recipient: String

        public var isPostQuantum: Bool { AgeKeys.isPostQuantum(recipient) }
    }

    /// A fresh post-quantum (ML-KEM-768 + X25519) key pair, like `age-keygen -pq`.
    public static func generatePostQuantum() throws -> KeyPair {
        let key = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: Age.randomBytes(32), publicKey: nil)
        return KeyPair(identity: pqIdentityString(key), recipient: pqRecipientString(key.publicKey))
    }

    /// Whether a public or secret key string is a post-quantum one (by its
    /// prefix; says nothing about whether it parses).
    public static func isPostQuantum(_ key: String) -> Bool {
        let s = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("age1pq1") || s.uppercased().hasPrefix("AGE-SECRET-KEY-PQ-1")
    }

    static func pqIdentityString(_ key: XWingMLKEM768X25519.PrivateKey) -> String {
        Bech32.encode(hrp: "age-secret-key-pq-", data: key.seedRepresentation).uppercased()
    }

    static func pqRecipientString(_ key: XWingMLKEM768X25519.PublicKey) -> String {
        Bech32.encode(hrp: "age1pq", data: key.rawRepresentation)
    }

    /// Parse `AGE-SECRET-KEY-PQ-1…`; nil when it isn't one.
    public static func parsePostQuantumIdentity(_ text: String) -> XWingMLKEM768X25519.PrivateKey? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("AGE-SECRET-KEY-PQ-1"), let (hrp, data) = Bech32.decode(s),
              hrp == "age-secret-key-pq-", data.count == 32 else { return nil }
        return try? XWingMLKEM768X25519.PrivateKey(seedRepresentation: data, publicKey: nil)
    }

    /// Parse `age1pq1…`; nil when it isn't one.
    public static func parsePostQuantumRecipient(_ text: String) -> XWingMLKEM768X25519.PublicKey? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("age1pq1"), let (hrp, data) = Bech32.decode(s), hrp == "age1pq",
              data.count == 1216 else { return nil }
        return try? XWingMLKEM768X25519.PublicKey(rawRepresentation: data)
    }

    /// Any identity string (classic or post-quantum) as an `Age.Identity`.
    public static func identity(from text: String) -> Age.Identity? {
        if let key = parseIdentity(text) { return .x25519(key) }
        return parsePostQuantumIdentity(text).map { .mlkem768x25519($0) }
    }

    /// Any public key string (classic or post-quantum) as an `Age.Recipient`.
    public static func recipient(from text: String) -> Age.Recipient? {
        if let key = parseRecipient(text) { return .x25519(key) }
        return parsePostQuantumRecipient(text).map { .mlkem768x25519($0) }
    }

    /// Whether `text` is an age public key of either type.
    public static func isRecipient(_ text: String) -> Bool {
        recipient(from: text) != nil
    }

    /// A fresh X25519 (classic) key pair.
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

    /// The public key of an identity string (classic or post-quantum).
    public static func recipient(ofIdentity text: String) -> String? {
        if let key = parseIdentity(text) { return recipientString(key.publicKey) }
        return parsePostQuantumIdentity(text).map { pqRecipientString($0.publicKey) }
    }

    /// The identities in an `age-keygen` key file (comment lines and blank
    /// lines skipped), as (identity, recipient) pairs.
    public static func parseKeyFile(_ text: String) -> [KeyPair] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.hasPrefix("#") else { return nil }
            if let key = parseIdentity(s) {
                return KeyPair(identity: identityString(key), recipient: recipientString(key.publicKey))
            }
            guard let key = parsePostQuantumIdentity(s) else { return nil }
            return KeyPair(identity: pqIdentityString(key), recipient: pqRecipientString(key.publicKey))
        }
    }

    /// The `age-keygen` file format for one key pair.
    public static func keyFile(identity: String, recipient: String, created: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter().string(from: created)
        return "# created: \(stamp)\n# public key: \(recipient)\n\(identity)\n"
    }
}
