import CryptoKit
import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// Generation-2 key handling: the random **Vault key** wrapped by a **Key
/// encryption key** derived from the master password.
///
/// `KEK = Argon2id(master password, salt, 256 MiB, 4 passes, 4 lanes)`;
/// the wrapped key is AES-256-GCM(KEK, vault key) with the key id, the salt
/// and the Argon2 parameters as associated data, so editing any of them makes
/// the unwrap fail (read as a wrong password). The header HMAC key is
/// `HKDF(KEK)`, so checking a password guess against the header costs the
/// full Argon2 run too (generation 1's header HMAC used a cheaper 16 MiB
/// derivation, which made it the cheapest place to test a guess).
///
/// Every device of one vault holds the same wrapped key: the Mac publishes
/// it through the hub (`VaultKeyringInfo` on `get_salt` / `set_salt`) and a
/// phone adopts it. Raising the Argon2 cost later only re-wraps the key; the
/// data is not re-encrypted.
enum VaultKeyring {
    /// Argon2id cost of the key encryption key.
    static let iterations: UInt32 = 4
    static let memory: UInt32 = 262_144  // KiB = 256 MiB
    static let parallelism: UInt32 = 4

    /// Generation-1 vaults derived their key with these (KDFParameters'
    /// defaults). A generation-2 header records the ones it came from in
    /// `legacy`; this is the fallback for a vault that never had any.
    static let legacyIterations: UInt32 = 3
    static let legacyMemory: UInt32 = 65_536
    static let legacyParallelism: UInt32 = 4

    /// How long after a switch a vault keeps deriving its generation-1 key at
    /// unlock, to open values a not-yet-switched device sends meanwhile.
    static let legacyWindow: TimeInterval = 30 * 24 * 3600

    static func newKeyID() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func newVaultKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    static func kekParameters(salt: Data) -> VaultCrypto.KDFParameters {
        VaultCrypto.KDFParameters(salt: salt, iterations: iterations, memory: memory, parallelism: parallelism)
    }

    static func legacyParameters(salt: Data, from legacy: VaultHeader.Legacy?) -> VaultCrypto.KDFParameters {
        VaultCrypto.KDFParameters(
            salt: salt,
            iterations: legacy?.iterations ?? legacyIterations,
            memory: legacy?.memory ?? legacyMemory,
            parallelism: legacy?.parallelism ?? legacyParallelism)
    }

    private static func associatedData(keyID: String, kdf: VaultCrypto.KDFParameters) -> Data {
        Data("orchestrator-vault-key-v2|\(keyID)|\(kdf.salt.base64EncodedString())|\(kdf.iterations)|\(kdf.memory)|\(kdf.parallelism)".utf8)
    }

    static func wrap(_ vaultKey: Data, kek: Data, keyID: String, kdf: VaultCrypto.KDFParameters) throws -> String {
        let box = try AES.GCM.seal(vaultKey, using: SymmetricKey(data: kek),
                                   authenticating: associatedData(keyID: keyID, kdf: kdf))
        guard let combined = box.combined else { throw VaultError.cryptoError("Could not wrap the vault key") }
        return combined.base64EncodedString()
    }

    /// The vault key, or `wrongPassword` when the KEK (or anything bound to
    /// it) doesn't match.
    static func unwrap(_ wrapped: String, kek: Data, keyID: String, kdf: VaultCrypto.KDFParameters) throws -> Data {
        guard let data = Data(base64Encoded: wrapped),
              let box = try? AES.GCM.SealedBox(combined: data),
              let key = try? AES.GCM.open(box, using: SymmetricKey(data: kek),
                                          authenticating: associatedData(keyID: keyID, kdf: kdf)),
              key.count == 32 else {
            throw VaultError.wrongPassword
        }
        return key
    }

    static func headerHMACKey(kek: Data) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: kek),
            info: Data("orchestrator-vault-header-hmac-v2".utf8),
            outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
    }

    /// A new generation-2 key: random vault key, KEK from the password,
    /// wrapped. Runs Argon2 (call off main).
    static func mint(password: String, salt: Data) throws -> (vaultKey: Data, info: VaultKeyringInfo, kek: Data) {
        let kdf = kekParameters(salt: salt)
        let kek = try VaultCrypto.deriveKey(password: password, parameters: kdf)
        let vaultKey = newVaultKey()
        let keyID = newKeyID()
        let wrapped = try wrap(vaultKey, kek: kek, keyID: keyID, kdf: kdf)
        let info = VaultKeyringInfo(keyID: keyID, wrappedKey: wrapped, iterations: kdf.iterations,
                                    memory: kdf.memory, parallelism: kdf.parallelism)
        return (vaultKey, info, kek)
    }

    /// Open a published keyring with the password. Runs Argon2 (call off
    /// main). Throws `wrongPassword` when it doesn't open.
    static func open(_ info: VaultKeyringInfo, salt: Data, password: String) throws -> (vaultKey: Data, kek: Data) {
        let kdf = parameters(of: info, salt: salt)
        let kek = try VaultCrypto.deriveKey(password: password, parameters: kdf)
        let vaultKey = try unwrap(info.wrappedKey, kek: kek, keyID: info.keyID, kdf: kdf)
        return (vaultKey, kek)
    }

    static func parameters(of info: VaultKeyringInfo, salt: Data) -> VaultCrypto.KDFParameters {
        VaultCrypto.KDFParameters(salt: salt, iterations: info.iterations, memory: info.memory,
                                  parallelism: info.parallelism)
    }

    /// The published form of a generation-2 header.
    static func info(of header: VaultHeader) -> VaultKeyringInfo? {
        guard let keyring = header.keyring else { return nil }
        return VaultKeyringInfo(keyID: keyring.id, wrappedKey: keyring.wrapped, iterations: header.kdf.iterations,
                                memory: header.kdf.memory, parallelism: header.kdf.parallelism)
    }
}
