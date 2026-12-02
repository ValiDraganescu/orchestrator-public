import CArgon2
import CryptoKit
import Foundation

/// Cryptographic operations for vault key derivation
/// Uses the embedded Argon2 C library
struct VaultCrypto {

    /// Argon2id parameters for key derivation
    struct KDFParameters: Codable, Equatable {
        let algorithm: String
        let salt: Data
        let iterations: UInt32
        let memory: UInt32  // in KB
        let parallelism: UInt32

        static let defaultIterations: UInt32 = 3
        static let defaultMemory: UInt32 = 65536  // 64 MB
        static let defaultParallelism: UInt32 = 4

        init(
            algorithm: String = "argon2id",
            salt: Data = VaultCrypto.generateSalt(),
            iterations: UInt32 = defaultIterations,
            memory: UInt32 = defaultMemory,
            parallelism: UInt32 = defaultParallelism
        ) {
            self.algorithm = algorithm
            self.salt = salt
            self.iterations = iterations
            self.memory = memory
            self.parallelism = parallelism
        }
    }

    /// Generate a cryptographically secure random salt (32 bytes)
    static func generateSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    /// Derive a 32-byte encryption key from password using Argon2id
    static func deriveKey(password: String, parameters: KDFParameters) throws -> Data {
        let passwordData = Data(password.utf8)
        let passwordBytes = [UInt8](passwordData)
        let saltBytes = [UInt8](parameters.salt)

        var hash = [UInt8](repeating: 0, count: 32)

        // Use Argon2id (type 2) via the embedded C library
        let result = argon2_hash(
            parameters.iterations,      // t_cost (time cost / iterations)
            parameters.memory,          // m_cost (memory in KiB)
            parameters.parallelism,     // parallelism
            passwordBytes,              // pwd
            passwordBytes.count,        // pwdlen
            saltBytes,                  // salt
            saltBytes.count,            // saltlen
            &hash,                      // hash output
            hash.count,                 // hashlen
            nil,                        // encoded (not needed)
            0,                          // encodedlen
            Argon2_id,                  // type (Argon2id)
            UInt32(ARGON2_VERSION_13.rawValue)  // version
        )

        guard result == ARGON2_OK.rawValue else {
            let errorMsg = String(cString: argon2_error_message(result))
            throw VaultError.cryptoError("Argon2 key derivation failed: \(errorMsg)")
        }

        return Data(hash)
    }

    /// Compute SHA-256 hash of data
    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Compute HMAC-SHA256 for header integrity
    static func hmacSHA256(key: Data, data: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey)
        return Data(mac)
    }

    /// Verify HMAC-SHA256
    static func verifyHMAC(key: Data, data: Data, expected: Data) -> Bool {
        let computed = hmacSHA256(key: key, data: data)
        return computed == expected
    }

    // MARK: - Header HMAC primitives (PRD_21 TASK_1)

    /// Domain-separation tag prepended to the master password before deriving
    /// the header-HMAC key. Distinct from the vault-encryption-key derivation
    /// (which uses the bare password) so the two outputs are unrelated even
    /// when they share the same salt and Argon2 parameters.
    static let headerHMACDomainTagV1 = "orchestrator-vault-header-hmac-v1"

    /// Argon2 parameters for the header-HMAC key. Lower cost than the vault
    /// encryption key (which uses `KDFParameters.default*`) because this key
    /// is derived on every unlock + every header write and is itself only
    /// used to authenticate a 512-byte header — not to encrypt content. The
    /// salt is shared with the vault key (`kdfParams.salt`) so a single
    /// header carries enough material to re-derive both keys.
    static let headerHMACIterations: UInt32 = 1
    static let headerHMACMemory: UInt32 = 16384      // 16 MiB
    static let headerHMACParallelism: UInt32 = 4

    /// Derive a 32-byte key for HMAC'ing the vault header.
    ///
    /// Uses Argon2id over `(domain-tag || password)` salted with
    /// `kdfParams.salt`. The domain-separation prefix is the only thing
    /// distinguishing this derivation from the vault encryption key — any
    /// change to the tag changes the output, by design.
    static func deriveHeaderHMACKey(password: String, kdfParams: KDFParameters) throws -> Data {
        let tagBytes = [UInt8](headerHMACDomainTagV1.utf8)
        let passwordBytes = tagBytes + [UInt8](password.utf8)
        let saltBytes = [UInt8](kdfParams.salt)

        var hash = [UInt8](repeating: 0, count: 32)

        let result = argon2_hash(
            headerHMACIterations,       // t_cost
            headerHMACMemory,           // m_cost (KiB)
            headerHMACParallelism,      // parallelism
            passwordBytes,              // pwd
            passwordBytes.count,        // pwdlen
            saltBytes,                  // salt
            saltBytes.count,            // saltlen
            &hash,                      // hash output
            hash.count,                 // hashlen
            nil,                        // encoded (not needed)
            0,                          // encodedlen
            Argon2_id,                  // type
            UInt32(ARGON2_VERSION_13.rawValue)
        )

        guard result == ARGON2_OK.rawValue else {
            let errorMsg = String(cString: argon2_error_message(result))
            throw VaultError.cryptoError("Argon2 header-HMAC key derivation failed: \(errorMsg)")
        }

        return Data(hash)
    }

    /// The canonical byte view of a header for HMAC purposes.
    ///
    /// Returns a JSON encoding with `.sortedKeys` + `.iso8601` (matching
    /// `VaultHeader.serialize`) of the header with `headerHMAC` cleared.
    /// No null-padding — this is the bytes-to-sign view, not the on-disk
    /// view. Excluding `headerHMAC` from the signed scope is what makes
    /// the signature self-contained: the HMAC value is written *into* the
    /// same header it authenticates.
    static func canonicalHeaderBytesForHMAC(header: VaultHeader) throws -> Data {
        var clone = header
        clone.headerHMAC = nil

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(clone)
    }

    /// Compute the header HMAC: 32-byte HMAC-SHA256 over the canonical
    /// bytes using `hmacKey` (which the caller derived via
    /// `deriveHeaderHMACKey`).
    static func computeHeaderHMAC(header: VaultHeader, hmacKey: Data) throws -> Data {
        let bytes = try canonicalHeaderBytesForHMAC(header: header)
        return hmacSHA256(key: hmacKey, data: bytes)
    }

    /// Verify a header HMAC in constant time. Uses CryptoKit's
    /// `HMAC<SHA256>.isValidAuthenticationCode`, whose internal compare is
    /// constant-time — preferred over the `==`-based `verifyHMAC` for any
    /// path where a timing side-channel could leak whether a tamper attempt
    /// is close to the real tag.
    static func verifyHeaderHMAC(header: VaultHeader, hmacKey: Data, expected: Data) throws -> Bool {
        let bytes = try canonicalHeaderBytesForHMAC(header: header)
        let key = SymmetricKey(data: hmacKey)
        return HMAC<SHA256>.isValidAuthenticationCode(expected, authenticating: bytes, using: key)
    }
}

// MARK: - Codable support for Data

extension VaultCrypto.KDFParameters {
    enum CodingKeys: String, CodingKey {
        case algorithm
        case salt
        case iterations
        case memory
        case parallelism
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        algorithm = try container.decode(String.self, forKey: .algorithm)
        let saltBase64 = try container.decode(String.self, forKey: .salt)
        guard let saltData = Data(base64Encoded: saltBase64) else {
            throw VaultError.headerParseError("Invalid salt encoding")
        }
        salt = saltData
        iterations = try container.decode(UInt32.self, forKey: .iterations)
        memory = try container.decode(UInt32.self, forKey: .memory)
        parallelism = try container.decode(UInt32.self, forKey: .parallelism)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(algorithm, forKey: .algorithm)
        try container.encode(salt.base64EncodedString(), forKey: .salt)
        try container.encode(iterations, forKey: .iterations)
        try container.encode(memory, forKey: .memory)
        try container.encode(parallelism, forKey: .parallelism)
    }
}
