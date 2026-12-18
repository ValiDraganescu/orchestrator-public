import Foundation

/// Unencrypted header stored at the beginning of the vault file.
/// Contains KDF parameters and the password verification token.
/// Size: 512 bytes for v2+, 256 bytes for v1 (padded with null bytes).
struct VaultHeader: Codable {
    static let headerSize = 512  // Current header size (v2+)
    static let legacyHeaderSize = 256  // v1 header size
    static let currentVersion = 3  // Bumped for headerHMAC integrity field (PRD_21 TASK_2)
    /// A generation-2 vault (`VaultKeys`): `kdf` is the key encryption key's
    /// Argon2 parameters, `keyring` the wrapped random vault key, `legacy`
    /// the generation-1 parameters it switched from. No verification token
    /// (the wrapped key's tag checks the password), and the header HMAC key
    /// comes from the KEK (`VaultKeyring.headerHMACKey`). Builds before it
    /// read a v4 header as tampered, so they refuse to open the vault rather
    /// than misread it.
    static let keyedVersion = 4
    static let verificationPlaintext = "VALENTINEOS_VAULT_VERIFICATION_v1"

    /// The wrapped vault key of a v4 header.
    struct Keyring: Codable, Equatable {
        /// Random id shared by every device holding this key.
        let id: String
        /// base64 AES-256-GCM(KEK, vault key) (`VaultKeyring.wrap`).
        let wrapped: String
    }

    /// The generation-1 Argon2 parameters (same salt) a v4 vault switched
    /// from, so it can derive the old key: to open values sealed before the
    /// switch until `until`, and to switch back.
    struct Legacy: Codable, Equatable {
        let iterations: UInt32
        let memory: UInt32
        let parallelism: UInt32
        let until: Date
    }

    let version: Int
    let kdf: VaultCrypto.KDFParameters
    var keyring: Keyring?
    var legacy: Legacy?
    /// Encrypted verification token (base64) - used to verify password on unlock
    var verificationToken: String?
    /// Vault-level high-water rev — the largest server Rev observed by any
    /// successful merge-aware pull. Optional on read so legacy headers (which
    /// never carried this field) decode cleanly; written as JSON `null` until
    /// PRD_20 TASK_2 introduces the pull that populates it.
    var lastSeenRev: Int64?
    /// Base64-encoded HMAC-SHA256 over the canonical header bytes
    /// (see `VaultCrypto.canonicalHeaderBytesForHMAC`). Populated by PRD_21
    /// TASK_2 (create/unlock paths); this task introduces the field shell
    /// only — no path writes a non-nil value yet. Omitted from JSON when nil
    /// so legacy/in-flight headers serialise unchanged.
    var headerHMAC: String?

    init(
        version: Int = currentVersion,
        kdf: VaultCrypto.KDFParameters = VaultCrypto.KDFParameters(),
        verificationToken: String? = nil,
        lastSeenRev: Int64? = nil,
        headerHMAC: String? = nil,
        keyring: Keyring? = nil,
        legacy: Legacy? = nil
    ) {
        self.version = version
        self.kdf = kdf
        self.verificationToken = verificationToken
        self.lastSeenRev = lastSeenRev
        self.headerHMAC = headerHMAC
        self.keyring = keyring
        self.legacy = legacy
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case kdf
        case verificationToken
        case lastSeenRev
        case headerHMAC
        case keyring
        case legacy
    }

    /// The key generation this header's vault is sealed under.
    var generation: VaultKeys.Generation { keyring == nil ? .cbc : .gcm }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.kdf = try container.decode(VaultCrypto.KDFParameters.self, forKey: .kdf)
        self.verificationToken = try container.decodeIfPresent(String.self, forKey: .verificationToken)
        // Legacy headers (pre-PRD_20) omit lastSeenRev entirely — decode as nil.
        self.lastSeenRev = try container.decodeIfPresent(Int64.self, forKey: .lastSeenRev)
        // Pre-PRD_21 headers omit headerHMAC entirely — decode as nil.
        self.headerHMAC = try container.decodeIfPresent(String.self, forKey: .headerHMAC)
        self.keyring = try container.decodeIfPresent(Keyring.self, forKey: .keyring)
        self.legacy = try container.decodeIfPresent(Legacy.self, forKey: .legacy)
    }

    /// Always emit `lastSeenRev` (as JSON `null` when nil) so the field is
    /// visible on disk from the first write — PRD_20 TASK_1 acceptance
    /// criterion. `headerHMAC` uses omit-when-nil so headers written before
    /// PRD_21 TASK_2 lands stay byte-identical to today.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(kdf, forKey: .kdf)
        try container.encodeIfPresent(verificationToken, forKey: .verificationToken)
        if let rev = lastSeenRev {
            try container.encode(rev, forKey: .lastSeenRev)
        } else {
            try container.encodeNil(forKey: .lastSeenRev)
        }
        try container.encodeIfPresent(headerHMAC, forKey: .headerHMAC)
        // Omitted when nil, so a v3 header's bytes (and HMAC) are unchanged.
        try container.encodeIfPresent(keyring, forKey: .keyring)
        try container.encodeIfPresent(legacy, forKey: .legacy)
    }

    /// Parse header from file data
    static func parse(from data: Data) throws -> VaultHeader {
        // Accept both legacy (256) and current (512) header sizes
        guard data.count >= legacyHeaderSize else {
            throw VaultError.headerParseError("Header too short")
        }

        // Extract available header bytes (up to current headerSize)
        let headerData = data.prefix(min(data.count, headerSize))

        // Find null terminator or use full data
        let jsonData: Data
        if let nullIndex = headerData.firstIndex(of: 0) {
            jsonData = headerData.prefix(upTo: nullIndex)
        } else {
            jsonData = headerData
        }

        guard !jsonData.isEmpty else {
            throw VaultError.headerParseError("Empty header")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            return try decoder.decode(VaultHeader.self, from: jsonData)
        } catch {
            throw VaultError.headerParseError("JSON decode error: \(error.localizedDescription)")
        }
    }

    /// Serialize header to exactly 256 bytes (padded with nulls)
    func serialize() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        let jsonData = try encoder.encode(self)

        guard jsonData.count <= VaultHeader.headerSize else {
            throw VaultError.headerParseError("Header JSON exceeds \(VaultHeader.headerSize) bytes")
        }

        // Pad with null bytes to exactly 256 bytes
        var paddedData = jsonData
        paddedData.append(contentsOf: [UInt8](repeating: 0, count: VaultHeader.headerSize - jsonData.count))

        return paddedData
    }

}

// MARK: - File Operations

extension VaultHeader {
    /// Read header from vault file
    static func read(from url: URL) throws -> VaultHeader {
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { try? fileHandle.close() }

        guard let data = try fileHandle.read(upToCount: headerSize) else {
            throw VaultError.headerParseError("Could not read header data")
        }

        return try parse(from: data)
    }

    /// Write header to vault file (updates first headerSize bytes in place)
    func write(to url: URL) throws {
        let headerData = try serialize()

        let fileHandle = try FileHandle(forWritingTo: url)
        defer { try? fileHandle.close() }

        try fileHandle.seek(toOffset: 0)
        try fileHandle.write(contentsOf: headerData)
    }
}
