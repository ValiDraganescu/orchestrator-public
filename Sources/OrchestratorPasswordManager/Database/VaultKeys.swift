import CryptoKit
import CryptoSwift
import Foundation

/// The keys of an unlocked vault, and the field cipher that uses them.
///
/// A vault's data is sealed under one of two key generations:
///
/// - **Generation 1** (header v3 and older): the **Vault key** is
///   `Argon2id(master password, salt, 64 MiB)` itself. Fields are
///   AES-256-CBC (base64 of IV ‖ ciphertext, no authentication), attachment
///   bytes are format `0x01`.
/// - **Generation 2** (header v4): the **Vault key** is 32 random bytes,
///   wrapped in the header (and in the hub) by a key derived from the master
///   password (`VaultKeyring`). Fields are AES-256-GCM under an HKDF subkey,
///   written as `g1:` + base64(nonce ‖ ciphertext ‖ tag); attachment bytes
///   are format `0x02`.
///
/// The format of a sealed value says which generation sealed it (`g1:` and
/// `0x02` are only ever written under generation 2, CBC and `0x01` only under
/// generation 1), so a generation-2 vault still opens a generation-1 value
/// while it holds the old key as `legacy`: during the changeover a value can
/// arrive from a device that hasn't switched yet. Writes always use the
/// current generation's format.
struct VaultKeys {
    enum Generation: Int {
        case cbc = 1
        case gcm = 2
    }

    /// The key new values are sealed with.
    private(set) var current: Data
    let generation: Generation
    /// Generation-1 key kept by a generation-2 vault to open values sealed
    /// before the switch. Nil when not derived.
    private(set) var legacy: Data?

    init(current: Data, generation: Generation, legacy: Data? = nil) {
        self.current = current
        self.generation = generation
        self.legacy = generation == .gcm ? legacy : nil
    }

    /// Generation-1 keys: the Argon2id output used directly.
    static func cbc(_ key: Data) -> VaultKeys { VaultKeys(current: key, generation: .cbc) }

    /// The key that opens a generation-1 value, if this vault has one.
    var cbcKey: Data? { generation == .cbc ? current : legacy }
    /// The key that opens a generation-2 value, if this vault has one.
    var gcmKey: Data? { generation == .gcm ? current : nil }

    /// Overwrite every key byte, then drop them.
    mutating func zero() {
        Self.zero(&current)
        if legacy != nil {
            var l = legacy!
            Self.zero(&l)
            legacy = nil
        }
    }

    private static func zero(_ data: inout Data) {
        let count = data.count
        data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            for i in 0..<count { base.advanced(by: i).storeBytes(of: UInt8(0), as: UInt8.self) }
        }
    }
}

// MARK: - Field cipher

extension VaultKeys {
    /// Prefix of a generation-2 field. `:` is not in the base64 alphabet, so
    /// a generation-1 value can never start with it, and a build that only
    /// knows CBC fails to base64-decode it (a clean "can't decrypt"), never
    /// mistaking it for CBC.
    static let gcmFieldPrefix = "g1:"

    static func isGCMField(_ value: String) -> Bool { value.hasPrefix(gcmFieldPrefix) }

    /// Subkey for fields, so the field cipher, attachments and password
    /// fingerprints never share a key.
    static func fieldKey(_ key: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            info: Data("orchestrator-vault-field-v2".utf8),
            outputByteCount: 32)
    }

    /// Seal a string in the current generation's format. Nil for nil / "".
    func seal(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        switch generation {
        case .cbc:
            return Self.sealCBC(Data(value.utf8), key: current)
        case .gcm:
            guard let box = try? CryptoKit.AES.GCM.seal(Data(value.utf8), using: Self.fieldKey(current)),
                  let combined = box.combined else { return nil }
            return Self.gcmFieldPrefix + combined.base64EncodedString()
        }
    }

    /// Open a sealed string of either generation. Nil when this vault has no
    /// key for its generation, or it doesn't open (wrong key, tampered,
    /// corrupt).
    func open(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if Self.isGCMField(value) {
            guard let key = gcmKey,
                  let data = Data(base64Encoded: String(value.dropFirst(Self.gcmFieldPrefix.count))),
                  let box = try? CryptoKit.AES.GCM.SealedBox(combined: data),
                  let plain = try? CryptoKit.AES.GCM.open(box, using: Self.fieldKey(key)) else { return nil }
            return String(data: plain, encoding: .utf8)
        }
        guard let key = cbcKey else { return nil }
        return Self.openCBC(value, key: key).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// True when `value` is sealed in the current generation's format.
    func isCurrent(_ value: String) -> Bool {
        Self.isGCMField(value) == (generation == .gcm)
    }

    /// `value` in the current generation's format: as it is when it already
    /// is, re-sealed when it's an older one this vault can open, nil when it
    /// can't be opened.
    func resealed(_ value: String) -> String? {
        if isCurrent(value) { return value }
        return open(value).flatMap { seal($0) }
    }

    // Generation 1: AES-256-CBC, PKCS#7, base64(IV ‖ ciphertext).

    static func sealCBC(_ plain: Data, key: Data) -> String? {
        let iv = CryptoSwift.AES.randomIV(CryptoSwift.AES.blockSize)
        guard let aes = try? CryptoSwift.AES(key: [UInt8](key), blockMode: CBC(iv: iv), padding: .pkcs7),
              let encrypted = try? aes.encrypt([UInt8](plain)) else { return nil }
        return Data(iv + encrypted).base64EncodedString()
    }

    static func openCBC(_ value: String, key: Data) -> [UInt8]? {
        guard let data = Data(base64Encoded: value), data.count > CryptoSwift.AES.blockSize else { return nil }
        let bytes = [UInt8](data)
        let iv = Array(bytes.prefix(CryptoSwift.AES.blockSize))
        guard let aes = try? CryptoSwift.AES(key: [UInt8](key), blockMode: CBC(iv: iv), padding: .pkcs7) else { return nil }
        return try? aes.decrypt(Array(bytes.dropFirst(CryptoSwift.AES.blockSize)))
    }
}

// MARK: - Attachment bytes

extension VaultKeys {
    /// `0x01`: sealed under a generation-1 key. `0x02`: generation 2. Both
    /// are one format byte + AES-256-GCM combined (nonce ‖ ciphertext ‖ tag)
    /// under `attachmentKey`; only the key behind them differs.
    static let attachmentFormatCBCGeneration: UInt8 = 0x01
    static let attachmentFormatGCMGeneration: UInt8 = 0x02

    static func attachmentKey(_ key: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            info: Data("orchestrator-vault-attachment-v1".utf8),
            outputByteCount: 32)
    }

    var attachmentFormat: UInt8 {
        generation == .gcm ? Self.attachmentFormatGCMGeneration : Self.attachmentFormatCBCGeneration
    }

    func sealAttachment(_ data: Data) throws -> Data {
        let box = try CryptoKit.AES.GCM.seal(data, using: Self.attachmentKey(current))
        guard let combined = box.combined else {
            throw VaultError.cryptoError("Could not encrypt the attachment")
        }
        var out = Data([attachmentFormat])
        out.append(combined)
        return out
    }

    func openAttachment(_ sealed: Data) throws -> Data {
        let key: Data?
        switch sealed.first {
        case Self.attachmentFormatCBCGeneration: key = cbcKey
        case Self.attachmentFormatGCMGeneration: key = gcmKey
        default: throw VaultError.corruptedData("Unknown attachment format")
        }
        guard let key else {
            throw VaultError.cryptoError("This attachment was sealed with the vault's previous key, which isn't loaded")
        }
        let box = try CryptoKit.AES.GCM.SealedBox(combined: sealed.dropFirst())
        return try CryptoKit.AES.GCM.open(box, using: Self.attachmentKey(key))
    }

    func isCurrentAttachment(_ sealed: Data) -> Bool { sealed.first == attachmentFormat }
}
