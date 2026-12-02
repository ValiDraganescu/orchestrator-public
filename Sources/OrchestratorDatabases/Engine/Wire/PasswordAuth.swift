import Foundation
import CryptoKit
import CommonCrypto

/// Postgres's MD5 password answer: `"md5" + md5hex(md5hex(password + user) + salt)`.
enum MD5Password {
    static func response(user: String, password: String, salt: [UInt8]) -> String {
        let inner = hex(Insecure.MD5.hash(data: Data((password + user).utf8)))
        return "md5" + hex(Insecure.MD5.hash(data: Data(inner.utf8) + Data(salt)))
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// The client side of SCRAM-SHA-256 (RFC 5802 / 7677) without channel
/// binding (`n,,`). Postgres ignores the SCRAM user name (it uses the
/// startup user), so it sends an empty one; tests pass RFC 7677's.
struct SCRAMClient {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    let user: String
    let password: String
    let clientNonce: String
    private(set) var clientFirstBare = ""
    private var expectedServerSignature: [UInt8]?

    init(user: String = "", password: String, clientNonce: String = SCRAMClient.makeNonce()) {
        self.user = user
        self.password = password
        self.clientNonce = clientNonce
    }

    static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 18)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    /// `n,,n=<user>,r=<nonce>`.
    mutating func clientFirstMessage() -> String {
        let escaped = user.replacingOccurrences(of: "=", with: "=3D").replacingOccurrences(of: ",", with: "=2C")
        clientFirstBare = "n=\(escaped),r=\(clientNonce)"
        return "n,," + clientFirstBare
    }

    /// The client-final-message for the server-first-message.
    mutating func clientFinalMessage(serverFirst: String) throws -> String {
        let attrs = Self.attributes(serverFirst)
        guard let nonce = attrs["r"], nonce.hasPrefix(clientNonce), nonce.count > clientNonce.count else {
            throw Failure(description: "SCRAM: the server's nonce does not extend ours")
        }
        guard let saltText = attrs["s"], let salt = Data(base64Encoded: saltText) else {
            throw Failure(description: "SCRAM: no salt from the server")
        }
        guard let iterations = attrs["i"].flatMap({ Int($0) }), iterations > 0 else {
            throw Failure(description: "SCRAM: no iteration count from the server")
        }
        // SASLprep's main step is NFKC; Postgres falls back to the raw
        // bytes when a password isn't valid for it, which ASCII never is.
        let normalized = password.precomposedStringWithCompatibilityMapping
        let salted = Self.pbkdf2(password: Array(normalized.utf8), salt: Array(salt), iterations: iterations)
        let clientKey = Self.hmac(key: salted, Array("Client Key".utf8))
        let storedKey = Array(SHA256.hash(data: clientKey))
        let withoutProof = "c=biws,r=\(nonce)"
        let authMessage = Array("\(clientFirstBare),\(serverFirst),\(withoutProof)".utf8)
        let signature = Self.hmac(key: storedKey, authMessage)
        let proof = zip(clientKey, signature).map { $0 ^ $1 }
        let serverKey = Self.hmac(key: salted, Array("Server Key".utf8))
        expectedServerSignature = Self.hmac(key: serverKey, authMessage)
        return withoutProof + ",p=" + Data(proof).base64EncodedString()
    }

    /// Checks the server-final-message's signature: proves the server knew
    /// the password too.
    func verify(serverFinal: String) throws {
        let attrs = Self.attributes(serverFinal)
        if let error = attrs["e"] { throw Failure(description: "SCRAM: the server refused: \(error)") }
        guard let v = attrs["v"], let signature = Data(base64Encoded: v), let expected = expectedServerSignature,
              Array(signature) == expected else {
            throw Failure(description: "SCRAM: the server's signature does not match (not the server we meant to reach?)")
        }
    }

    private static func attributes(_ message: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in message.split(separator: ",") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            out[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        return out
    }

    private static func hmac(key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    private static func pbkdf2(password: [UInt8], salt: [UInt8], iterations: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        // An empty password still needs a valid pointer.
        let storage = password.isEmpty ? [0] : password
        storage.withUnsafeBufferPointer { pw in
            pw.baseAddress!.withMemoryRebound(to: Int8.self, capacity: pw.count) { pwPtr in
                _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwPtr, password.count, salt, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, out.count)
            }
        }
        return out
    }
}
