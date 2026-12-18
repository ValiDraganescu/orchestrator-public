import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// What the vault is sealed with, for the encryption sheet.
public struct VaultEncryptionStatus: Equatable, Sendable {
    /// 1: AES-256-CBC under the Argon2 output. 2: AES-256-GCM under a
    /// random key wrapped by the Argon2 output.
    public let generation: Int
    public let fieldCipher: String
    public let keyDerivation: String
    /// The generation-2 key's id, shared by every device holding it.
    public let keyID: String?
    /// Until when the vault still derives its generation-1 key at unlock.
    public let legacyUntil: Date?
    /// False after a switch back: the Mac then stays on generation 1 until
    /// upgraded again by hand.
    public let upgradesAutomatically: Bool
}

/// Key changes across devices (`VaultKeys`, `VaultKeyring`,
/// `VaultDatabase+Rekey`). Shared with the iOS target.
///
/// The Mac leads (it owns the hub, `VaultSyncChannel.seedsEmptyHub`): on the
/// first unlock with this build it pulls what the phone sent, switches its
/// vault to generation 2 (backups first), publishes the wrapped key on the
/// hub (`set_salt` with `keyring`, which backs the hub up) and sends every
/// entry and attachment again under the new key. A phone follows: whenever
/// the hub's key id isn't its own it stops syncing and locks, and its next
/// unlock (which has the password) adopts the hub's key, re-seals its own
/// copy and re-pulls everything. Switching back (`revertVaultKey`, Mac only)
/// is the same dance towards generation 1, and the phone follows it the same
/// way.
extension PasswordManagerViewModel {
    /// `metadata` flag: "off" after a switch back, so the Mac doesn't
    /// upgrade again on its next unlock.
    static let keyUpgradeMetadataKey = "key_upgrade"

    /// True on the device that decides the vault's key: the Mac (owner of
    /// the hub), or any device with no link at all.
    var leadsKeyChanges: Bool { sync?.seedsEmptyHub ?? true }

    /// Id of the key the vault is sealed with ("" for generation 1). Read
    /// from the header in memory, so a view body may use it: an entry view
    /// keyed on it is rebuilt after a key change (`PasswordEntry ==` compares
    /// ids only, so the re-sealed entry alone wouldn't refresh it).
    public var vaultKeyID: String { database.keyID }

    public var vaultEncryption: VaultEncryptionStatus? {
        guard isUnlocked, let header = database.header else { return nil }
        let kdf = header.kdf
        let derivation = "Argon2id, \(kdf.memory / 1024) MiB, \(kdf.iterations) passes, \(kdf.parallelism) lanes"
        return VaultEncryptionStatus(
            generation: header.generation.rawValue,
            fieldCipher: header.generation == .gcm ? "AES-256-GCM" : "AES-256-CBC",
            keyDerivation: derivation,
            keyID: header.keyring?.id,
            legacyUntil: header.legacy?.until,
            upgradesAutomatically: database.metadataValue(Self.keyUpgradeMetadataKey) != "off")
    }

    // MARK: - After unlock

    func afterUnlock(password: String) async {
        if leadsKeyChanges {
            // Take in what the other devices sent under the current key
            // first, so nothing they wrote is left sealed under it.
            await pullFromLink()
            if database.header?.generation == .cbc,
               database.metadataValue(Self.keyUpgradeMetadataKey) != "off" {
                do {
                    try await upgradeVaultKey(password: password, passwordVerified: true)
                } catch {
                    vaultKeyNotice = "Couldn't upgrade the vault's encryption: \(error.localizedDescription)"
                    Log.info("afterUnlock: key upgrade failed: \(error)")
                }
            }
        } else {
            await followHubKey(password: password)
            await pullFromLink()
        }
    }

    /// The hub's key isn't this vault's. Returns true when the pull may go
    /// on: the Mac republishes its key and resends everything; a phone
    /// locks and waits for an unlock to switch.
    func reconcileHubKey(_ sync: VaultSyncChannel) async -> Bool {
        if leadsKeyChanges {
            guard !vaultKeyChangeRunning else { return false }
            Log.info("reconcileHubKey: hub key differs from the Mac's (\(database.keyID.isEmpty ? "gen1" : database.keyID)); republishing")
            do {
                try database.markAllEntriesPending()
                try await publishKeyAndResend(sync)
            } catch {
                Log.info("reconcileHubKey: republish failed: \(error)")
            }
            return false
        }
        guard !vaultKeyChangeRunning else { return false }
        // Already tried this key and couldn't (the notice says why): stay
        // open, just don't sync, instead of locking on every pull.
        if let failed = failedFollowKeyID, failed == (try? await sync.getSalt())?.keyring?.keyID ?? "" {
            return false
        }
        vaultKeyNotice = "Your Mac changed this vault's encryption key. Unlock again to switch to it."
        lock()
        return false
    }

    /// Mac: put this vault's key on the hub, then send every pending entry
    /// and attachment (all of them, after a switch).
    func publishKeyAndResend(_ sync: VaultSyncChannel) async throws {
        guard let header = database.header else { return }
        _ = try await sync.setSalt(header.kdf.salt.base64EncodedString(), baseRev: nil,
                                   keyring: VaultKeyring.info(of: header))
        await resendPendingEntries(sync)
        await syncAttachments()
    }

    /// Send every pending entry, one after the other, and reload once at
    /// the end (like `seedLink`). `pushPendingEntries` reloads the list
    /// after every acknowledgement, which is fine for a few rows and far
    /// too slow for a whole vault. Rows that fail stay pending for the
    /// usual retry.
    private func resendPendingEntries(_ sync: VaultSyncChannel) async {
        guard let key = database.encryptionKey else { return }
        let pending = (try? database.fetchPendingPushEntries()) ?? []
        var sent = 0
        var failed = 0
        for entry in pending {
            guard isUnlocked else { break }
            do {
                let result: VaultRevResult
                if entry.deletedAt != nil {
                    result = try await sync.vaultDelete(id: entry.id)
                } else {
                    let fields = (try? database.fetchCustomFields(forEntry: entry.id)) ?? []
                    result = try await sync.vaultUpsert(
                        VaultEntryCodec.encryptForUpload(entry, fields: fields, key: key))
                }
                try database.markPushed(id: entry.id, rev: result.rev)
                sent += 1
            } catch {
                failed += 1
                Log.info("resendPendingEntries: \(entry.id) failed, still pending: \(error)")
            }
        }
        Log.info("resendPendingEntries: sent \(sent), \(failed) failed")
        try? loadData()
    }

    // MARK: - Mac: upgrade and switch back

    /// Switch a generation-1 vault to generation 2 (random key wrapped by
    /// Argon2id at `VaultKeyring`'s cost, AES-256-GCM fields), publish it,
    /// resend everything. Backs the vault up first.
    public func upgradeVaultKey(password: String, passwordVerified: Bool = false) async throws {
        guard isUnlocked, let header = database.header, header.generation == .cbc,
              let from = database.encryptionKey, !vaultKeyChangeRunning else { return }
        if !passwordVerified, try await !VaultDatabase.verifyPassword(password) {
            throw PasswordManagerError.unlockFailed("Incorrect password")
        }
        vaultKeyChangeRunning = true
        defer { vaultKeyChangeRunning = false }

        let salt = header.kdf.salt
        var (vaultKey, info, kek) = try await Task.detached(priority: .userInitiated) {
            try VaultKeyring.mint(password: password, salt: salt)
        }.value
        defer { kek.resetBytes(in: 0..<kek.count) }
        let target = VaultKeys(current: vaultKey, generation: .gcm, legacy: from.current)
        vaultKey.resetBytes(in: 0..<vaultKey.count)
        let newHeader = VaultHeader(
            version: VaultHeader.keyedVersion,
            kdf: VaultKeyring.parameters(of: info, salt: salt),
            lastSeenRev: header.lastSeenRev,
            keyring: .init(id: info.keyID, wrapped: info.wrappedKey),
            legacy: .init(iterations: header.kdf.iterations, memory: header.kdf.memory,
                          parallelism: header.kdf.parallelism, until: Date().addingTimeInterval(VaultKeyring.legacyWindow)))
        try database.rekey(from: from, to: target, header: newHeader, hmacKey: VaultKeyring.headerHMACKey(kek: kek),
                           authority: true, reason: "pre-key-upgrade-\(info.keyID)")
        try database.setMetadataValue(Self.keyUpgradeMetadataKey, "on")
        passwordHealthCache = [:]
        try loadData()
        vaultKeyNotice = nil
        if let sync { try await publishKeyAndResend(sync) }
    }

    /// Switch a generation-2 vault back to generation 1 (the Argon2 output
    /// at the parameters it upgraded from, AES-256-CBC fields), publish
    /// that, resend everything, and stop upgrading automatically. The
    /// iPhone follows at its next unlock. Backs the vault up first.
    public func revertVaultKey(password: String) async throws {
        guard isUnlocked, let header = database.header, header.generation == .gcm,
              !vaultKeyChangeRunning else { return }
        vaultKeyChangeRunning = true
        defer { vaultKeyChangeRunning = false }
        let from: VaultKeys
        do {
            (from, _) = try await VaultDatabase.unlockKeyed(header: header, password: password, forceLegacy: true)
        } catch VaultError.wrongPassword {
            throw PasswordManagerError.unlockFailed("Incorrect password")
        }
        try await switchToGenerationOne(from: from, header: header, password: password, authority: true)
        try database.setMetadataValue(Self.keyUpgradeMetadataKey, "off")
        passwordHealthCache = [:]
        try loadData()
        if let sync { try await publishKeyAndResend(sync) }
    }

    /// Re-seal under the generation-1 key `from.legacy` (derived with the
    /// header's legacy parameters) and write a v3 header for it.
    private func switchToGenerationOne(from: VaultKeys, header: VaultHeader, password: String,
                                       authority: Bool) async throws {
        guard let old = from.legacy else { throw VaultError.cryptoError("The previous key isn't loaded") }
        let params = VaultKeyring.legacyParameters(salt: header.kdf.salt, from: header.legacy)
        let hmacKey = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.deriveHeaderHMACKey(password: password, kdfParams: params)
        }.value
        let target = VaultKeys.cbc(old)
        let newHeader = VaultHeader(
            kdf: params,
            verificationToken: target.seal(VaultHeader.verificationPlaintext),
            lastSeenRev: authority ? header.lastSeenRev : 0)
        try database.rekey(from: from, to: target, header: newHeader, hmacKey: hmacKey,
                           authority: authority, reason: "pre-key-revert-\(header.keyring?.id ?? "gen2")")
    }

    // MARK: - Phone: follow the hub

    /// Adopt the hub's key when it isn't this vault's: re-seal this copy
    /// under it and re-pull everything. Needs the password (it opens the
    /// hub's wrapped key, or derives the generation-1 key on a switch back).
    func followHubKey(password: String) async {
        guard let sync, !vaultKeyChangeRunning, isUnlocked,
              let hub = try? await sync.getSalt(),
              let header = database.header,
              let current = database.encryptionKey else { return }
        let hubSalt = hub.salt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hubSalt.isEmpty, (hub.keyring?.keyID ?? "") != database.keyID else { return }
        guard Data(base64Encoded: hubSalt) == header.kdf.salt else {
            vaultKeyNotice = "The Mac holds a different vault (another salt); this copy wasn't changed."
            return
        }
        vaultKeyChangeRunning = true
        defer { vaultKeyChangeRunning = false }
        do {
            // The old keys, with the generation-1 key loaded so values sealed
            // before an earlier switch still open.
            let from: VaultKeys
            if header.generation == .gcm {
                (from, _) = try await VaultDatabase.unlockKeyed(header: header, password: password, forceLegacy: true)
            } else {
                from = current
            }
            if let info = hub.keyring {
                let salt = header.kdf.salt
                var (vaultKey, kek) = try await Task.detached(priority: .userInitiated) {
                    try VaultKeyring.open(info, salt: salt, password: password)
                }.value
                defer { kek.resetBytes(in: 0..<kek.count) }
                let legacyFrom: VaultHeader.Legacy = header.generation == .cbc
                    ? .init(iterations: header.kdf.iterations, memory: header.kdf.memory,
                            parallelism: header.kdf.parallelism, until: .distantPast)
                    : header.legacy ?? .init(iterations: VaultKeyring.legacyIterations, memory: VaultKeyring.legacyMemory,
                                             parallelism: VaultKeyring.legacyParallelism, until: .distantPast)
                let target = VaultKeys(current: vaultKey, generation: .gcm, legacy: from.cbcKey)
                vaultKey.resetBytes(in: 0..<vaultKey.count)
                let newHeader = VaultHeader(
                    version: VaultHeader.keyedVersion,
                    kdf: VaultKeyring.parameters(of: info, salt: salt),
                    lastSeenRev: 0,
                    keyring: .init(id: info.keyID, wrapped: info.wrappedKey),
                    legacy: .init(iterations: legacyFrom.iterations, memory: legacyFrom.memory,
                                  parallelism: legacyFrom.parallelism,
                                  until: Date().addingTimeInterval(VaultKeyring.legacyWindow)))
                try database.rekey(from: from, to: target, header: newHeader,
                                   hmacKey: VaultKeyring.headerHMACKey(kek: kek),
                                   authority: false, reason: "pre-key-follow-\(info.keyID)")
            } else {
                try await switchToGenerationOne(from: from, header: header, password: password, authority: false)
            }
            vaultKeyNotice = nil
            failedFollowKeyID = nil
            passwordHealthCache = [:]
            try loadData()
        } catch VaultError.wrongPassword {
            failedFollowKeyID = hub.keyring?.keyID ?? ""
            vaultKeyNotice = "The Mac's vault opens with a different master password than this iPhone's. Nothing was changed; sync is paused until they match."
        } catch {
            failedFollowKeyID = hub.keyring?.keyID ?? ""
            vaultKeyNotice = "Couldn't switch to the Mac's encryption key: \(error.localizedDescription). Nothing was lost; it will retry at the next unlock."
            Log.info("followHubKey failed: \(error)")
        }
    }
}
