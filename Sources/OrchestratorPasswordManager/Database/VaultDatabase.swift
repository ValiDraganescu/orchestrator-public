import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif
#if canImport(OrchestratorShared)
import OrchestratorShared
#endif
import SQLite3

/// SQLite database manager for the password vault.
/// Encrypts at the application level on individual column values
/// (`VaultKeys`: AES-256-GCM under a wrapped random key for a generation-2
/// vault, AES-256-CBC under the Argon2 output for a generation-1 one). The `.sqlite` file itself is a plain SQLite database; the ciphertext
/// lives in columns. Stored alongside Orchestrator's other state under
/// `~/Library/Application Support/<AppName>/vault/` where `<AppName>` comes
/// from `AppSupportNamespace.name` (`Orchestrator` for the live app,
/// `OrchestratorTest` for the sibling test bundle):
///   - `header.json` — KDF parameters + verification token (unencrypted)
///   - `vault.sqlite` — plain SQLite file holding ciphertext column values
public final class VaultDatabase {
    /// Directory containing both the header and SQLite files. On macOS this
    /// lives next to Orchestrator's other state in Application Support; on
    /// iOS the app sandbox confines per-app data to `Documents/`, so the
    /// vault lives at `Documents/vault/`. The on-disk shape (`header.json`
    /// + `vault.sqlite`) is identical so the same crypto code works without
    /// modification on both platforms.
    /// Test-only override. Setting this redirects every `vault.sqlite` /
    /// `header.json` operation to the given URL — used by the
    /// `OrchestratorPasswordManagerTests` target so unit tests don't
    /// trample the user's real vault at
    /// `~/Library/Application Support/Orchestrator/vault/`. Production
    /// code path keeps the default behaviour; nil means "use the
    /// AppSupport-derived path."
    nonisolated(unsafe) public static var testVaultDirectoryOverride: URL?

    public static var vaultDirectory: URL {
        if let override = testVaultDirectoryOverride {
            return override
        }
        let fm = FileManager.default
        #if os(iOS)
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documents.appendingPathComponent("vault")
        #else
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent(AppSupportNamespace.name)
            .appendingPathComponent("vault")
        #endif
    }

    /// Path to the unencrypted header JSON file.
    static var vaultURL: URL {
        vaultDirectory.appendingPathComponent("header.json")
    }

    /// Path to the SQLite database file holding ciphertext column values.
    static var sqliteURL: URL {
        vaultDirectory.appendingPathComponent("vault.sqlite")
    }

    /// The vault's keys while unlocked (`VaultKeys`). Nil while locked.
    var encryptionKey: VaultKeys?

    /// HMAC key for stamping `VaultHeader.headerHMAC`. Derived alongside
    /// `encryptionKey` at create / unlock via
    /// `VaultCrypto.deriveHeaderHMACKey` and held in RAM only. Nil while
    /// the vault is locked. Every header-write path requires this to be
    /// populated — see PRD_21 TASK_2. Zeroed via `secureZero` in `close()`
    /// using the same lifecycle as `encryptionKey`.
    private(set) var headerHMACKey: Data?

    /// PRD_21 TASK_4: set when a v2 → v3 migration write was attempted
    /// during the most recent `open(password:)` and FAILED. The unlock
    /// itself still succeeded — this is read by the viewmodel after
    /// `open` returns and surfaced as a non-blocking warning. Cleared on
    /// `close()`. Nil means "no migration attempted, or migration
    /// succeeded."
    private(set) var lastMigrationWarning: String?

    /// The vault header containing KDF parameters
    private(set) var header: VaultHeader?

    /// SQLite database pointer
    var db: OpaquePointer?

    /// Whether the database is currently open
    var isOpen: Bool { db != nil }

    // MARK: - Lifecycle

    init() {}

    deinit {
        close()
    }

    // MARK: - Vault Creation

    /// Check if a vault exists at the standard location
    static func vaultExists() -> Bool {
        FileManager.default.fileExists(atPath: vaultURL.path)
    }

    /// Create a new vault with the given master password.
    ///
    /// `salt` defaults to a freshly generated 32-byte value; pass an explicit
    /// salt when adopting an existing remote vault so the local KDF derivation
    /// matches the bytes the hub already has on file. The Argon2id
    /// iterations / memory / parallelism remain at the local defaults — the
    /// hub does not store those parameters, so all clients must agree on
    /// them via `VaultCrypto.KDFParameters` defaults.
    ///
    /// Three shapes:
    /// - no `salt`: a new generation-2 vault (random vault key, wrapped).
    /// - `salt` + `keyring`: adopting a hub's generation-2 vault; the
    ///   password must open `keyring` (else `wrongPassword`).
    /// - `salt` only: adopting a hub's generation-1 vault (key = Argon2
    ///   output with the generation-1 parameters).
    func create(password: String, salt: Data? = nil, keyring: VaultKeyringInfo? = nil) async throws {
        guard !VaultDatabase.vaultExists() else {
            throw VaultError.vaultAlreadyExists
        }

        // Create directory if needed
        try FileManager.default.createDirectory(
            at: VaultDatabase.vaultDirectory,
            withIntermediateDirectories: true
        )

        let unsigned: VaultHeader
        if let salt, keyring == nil {
            // Generation 1, the hub's salt round-tripped exactly so this
            // device derives the same key.
            let kdfParams = VaultCrypto.KDFParameters(salt: salt)
            let (key, hmacKey) = try await Task.detached(priority: .userInitiated) {
                (try VaultCrypto.deriveKey(password: password, parameters: kdfParams),
                 try VaultCrypto.deriveHeaderHMACKey(password: password, kdfParams: kdfParams))
            }.value
            self.encryptionKey = .cbc(key)
            self.headerHMACKey = hmacKey
            unsigned = VaultHeader(kdf: kdfParams,
                                   verificationToken: VaultKeys.cbc(key).seal(VaultHeader.verificationPlaintext))
        } else {
            let salt = salt ?? VaultCrypto.generateSalt()
            var (vaultKey, info, kek) = try await Task.detached(priority: .userInitiated) {
                if let keyring {
                    let opened = try VaultKeyring.open(keyring, salt: salt, password: password)
                    return (opened.vaultKey, keyring, opened.kek)
                }
                return try VaultKeyring.mint(password: password, salt: salt)
            }.value
            defer { kek.resetBytes(in: 0..<kek.count) }
            self.encryptionKey = VaultKeys(current: vaultKey, generation: .gcm)
            vaultKey.resetBytes(in: 0..<vaultKey.count)
            self.headerHMACKey = VaultKeyring.headerHMACKey(kek: kek)
            unsigned = VaultHeader(version: VaultHeader.keyedVersion,
                                   kdf: VaultKeyring.parameters(of: info, salt: salt),
                                   keyring: .init(id: info.keyID, wrapped: info.wrappedKey))
        }

        // Stamp the HMAC + write through the shared write helper so the
        // on-disk bytes are byte-identical to what an unlock-side
        // re-canonicalize would produce.
        try writeHeaderStampingHMAC(unsigned)

        // Open the database (will create SQLite portion after header)
        try openDatabase(isNewVault: true)

        // Create schema and seed the sentinel group every entry references.
        // The schema declares `entries.group_id TEXT NOT NULL REFERENCES
        // groups(id)` from the SecondMe-era model where groups were
        // first-class. We don't expose groups in the UI any more, but the
        // foreign key still has to point at a real row, so insert a
        // hidden "" sentinel during vault creation.
        try VaultSchema.createSchema(db: db!)
        try seedRootGroup()
        // Notes are sealed from the start in a new vault.
        try setMetadataValue(Self.notesSealedFlag, "1")
        try setMetadataValue(Self.keyIDMetadataKey, self.header?.keyring?.id ?? "")
    }

    /// Insert the sentinel group whose id every entry references.
    /// Idempotent: `INSERT OR IGNORE` so re-running is safe.
    private func seedRootGroup() throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }
        let now = ISO8601DateFormatter().string(from: Date())
        let sql = """
            INSERT OR IGNORE INTO groups
            (id, title, parent_id, icon, created_at, modified_at, deleted_at)
            VALUES ('', '', NULL, NULL, ?, ?, NULL);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare seed-group statement")
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, now, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, now, -1, SQLITE_TRANSIENT)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw VaultError.databaseError("Failed to seed root group (rc=\(rc)): \(msg)")
        }
    }

    // MARK: - Open/Close

    /// Open and unlock the vault with the master password
    func open(password: String) async throws {
        guard VaultDatabase.vaultExists() else {
            throw VaultError.noVaultExists
        }

        // A key switch that crashed between its database commit and its
        // header swap is finished (or dropped) here, before the header is
        // read (`VaultDatabase+Rekey`).
        try Self.settlePendingHeader()

        // Read header
        let header = try VaultHeader.read(from: VaultDatabase.vaultURL)
        self.header = header

        if header.keyring != nil {
            let (keys, hmacKey) = try await Self.unlockKeyed(header: header, password: password)
            try verifyHeaderTag(header, hmacKey: hmacKey)
            self.encryptionKey = keys
            self.headerHMACKey = hmacKey
            self.lastMigrationWarning = nil
            try openDatabase()
            try sealPlaintextNotesIfNeeded()
            return
        }

        // Derive key from password
        let key = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.deriveKey(password: password, parameters: header.kdf)
        }.value

        // Verify password by decrypting the verification token
        if let token = header.verificationToken {
            let decrypted = VaultKeys.cbc(key).open(token)
            if decrypted != VaultHeader.verificationPlaintext {
                throw VaultError.wrongPassword
            }
        }
        // Note: For vaults created before version 2 (no verification token),
        // we fall back to the old behavior (less secure but maintains compatibility)

        // PRD_21 TASK_3 — derive the header-HMAC key and (for v3+ headers
        // or v2 headers that already carry a tag) verify the stored HMAC
        // over the canonical bytes. The token check already fired above,
        // so the only way to reach this branch with the wrong key is to
        // have somehow guessed both: not a real failure mode. A mismatch
        // here means the file was edited outside Orchestrator — throw a
        // distinct error so the UI can render the fixed PRD-21 message
        // without a retry affordance.
        let hmacKey = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.deriveHeaderHMACKey(password: password, kdfParams: header.kdf)
        }.value

        // Verify runs when the header carries a tag, regardless of version
        // — TASK_4's defensive branch: a v2 header that's been hand-edited
        // to claim a `headerHMAC` is treated as v3 for the verify decision,
        // so a wrong-byte-flip on it can't masquerade as "needs migration."
        let shouldVerify = header.version >= 3 || header.headerHMAC != nil
        if shouldVerify {
            try verifyHeaderTag(header, hmacKey: hmacKey)
        }

        self.encryptionKey = .cbc(key)
        self.headerHMACKey = hmacKey
        self.lastMigrationWarning = nil

        // PRD_21 TASK_4 — legacy v2 vault one-shot migration. Runs after
        // (a) the token check (the user proved they know the master
        // password) and (b) the verify gate (which is a no-op for the
        // v2-with-nil-HMAC case but would have caught a v2-with-bad-HMAC).
        // Best-effort fail-open: a disk write failure here surfaces as a
        // non-blocking warning and the unlock still proceeds. The vault
        // stays at v2 and the next unlock retries the migration.
        if header.version < 3 && header.headerHMAC == nil {
            let migrated = VaultHeader(
                version: VaultHeader.currentVersion,
                kdf: header.kdf,
                verificationToken: header.verificationToken,
                lastSeenRev: header.lastSeenRev,
                headerHMAC: nil  // chokepoint stamps it
            )
            do {
                try writeHeaderStampingHMAC(migrated)
                // writeHeaderStampingHMAC updates self.header on success.
            } catch {
                // Fail-open: stay at v2, surface a warning, continue unlock.
                // `self.header` is still the on-disk v2 header (we set it
                // at the top of `open`); leaving it untouched means an
                // immediate `updateHeaderLastSeenRev` call would route
                // through the chokepoint and re-attempt a v2 write — but
                // updateHeaderLastSeenRev mutates `self.header.lastSeenRev`
                // first, so it'd re-stamp the v2 shape into a v3 shape via
                // the chokepoint anyway. That's fine — same migration via
                // a different path.
                lastMigrationWarning = "Vault header upgrade to v3 failed: \(error.localizedDescription). Will retry on next unlock."
            }
        }

        // Open database
        try openDatabase()

        // Notes became a secret field: seal any still stored as plaintext
        // (once per vault; needs the key, so it runs here, not in the
        // schema migration).
        try sealPlaintextNotesIfNeeded()
    }

    /// Check the header's HMAC; `headerTamperedError` when it's missing,
    /// malformed or doesn't match.
    private func verifyHeaderTag(_ header: VaultHeader, hmacKey: Data) throws {
        guard let b64 = header.headerHMAC, let expected = Data(base64Encoded: b64) else {
            // v3 header with no HMAC, or one that doesn't decode as
            // base64: TASK_2's write chokepoint guarantees every v3
            // header has a 32-byte tag, so this is tamper / corruption.
            throw VaultError.headerTamperedError
        }
        guard expected.count == 32 else {
            // Right shape (base64), wrong size — corrupted tag.
            throw VaultError.headerTamperedError
        }
        guard try VaultCrypto.verifyHeaderHMAC(header: header, hmacKey: hmacKey, expected: expected) else {
            throw VaultError.headerTamperedError
        }
    }

    /// A generation-2 header's keys: the KEK opens the wrapped vault key
    /// (`wrongPassword` when it doesn't), the header HMAC key comes from the
    /// KEK, and the generation-1 key is derived too while the header's
    /// legacy window is open. Argon2 runs off the caller's thread.
    static func unlockKeyed(header: VaultHeader, password: String, forceLegacy: Bool = false) async throws -> (VaultKeys, Data) {
        guard let keyring = header.keyring else { throw VaultError.cryptoError("Not a generation-2 vault") }
        return try await Task.detached(priority: .userInitiated) {
            var kek = try VaultCrypto.deriveKey(password: password, parameters: header.kdf)
            defer { kek.resetBytes(in: 0..<kek.count) }
            let vaultKey = try VaultKeyring.unwrap(keyring.wrapped, kek: kek, keyID: keyring.id, kdf: header.kdf)
            var legacy: Data?
            if forceLegacy || (header.legacy.map { Date() < $0.until } ?? false) {
                legacy = try VaultCrypto.deriveKey(
                    password: password,
                    parameters: VaultKeyring.legacyParameters(salt: header.kdf.salt, from: header.legacy))
            }
            return (VaultKeys(current: vaultKey, generation: .gcm, legacy: legacy), VaultKeyring.headerHMACKey(kek: kek))
        }.value
    }

    /// The key id of the vault's current key: the generation-2 key id, ""
    /// for a generation-1 vault. Compared with the hub's to tell whether
    /// this device holds the key the Mac published.
    var keyID: String { header?.keyring?.id ?? "" }

    /// Open the SQLite database
    /// - Parameter isNewVault: If true, skip migration check (schema will be created after)
    private func openDatabase(isNewVault: Bool = false) throws {
        // Application-level AES encryption at the record level — the SQLite
        // file itself is the standard format, kept in vaultDirectory.
        var dbPointer: OpaquePointer?

        let result = sqlite3_open_v2(
            VaultDatabase.sqliteURL.path,
            &dbPointer,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )

        guard result == SQLITE_OK, let db = dbPointer else {
            let errorMessage = sqlite3_errmsg(dbPointer).map { String(cString: $0) } ?? "Unknown error"
            throw VaultError.databaseError("Failed to open database: \(errorMessage)")
        }

        self.db = db

        // Enable foreign keys
        try execute("PRAGMA foreign_keys = ON;")

        // Check for and run migrations (skip for new vaults - schema created separately).
        // CAREFUL: a vault holds the user's real credentials. Before any
        // `ALTER TABLE` lands we snapshot header.json + vault.sqlite to a
        // timestamped sibling so a botched migration can be hand-rolled back.
        if !isNewVault {
            let currentVersion = VaultSchema.getVersion(db: db)
            if currentVersion < VaultSchema.currentVersion {
                let backups = VaultDatabase.backupVault(reason: "pre-migrate-v\(currentVersion)-to-v\(VaultSchema.currentVersion)")
                do {
                    try VaultSchema.migrate(db: db, from: currentVersion)
                } catch {
                    // Migration partially applied — surface the backup
                    // path so the user can swap it back in manually.
                    let backupHint = backups.first ?? "<no backup>"
                    throw VaultError.databaseError("Vault migration v\(currentVersion)→v\(VaultSchema.currentVersion) failed: \(error.localizedDescription). A pre-migration backup was written to: \(backupHint). Close Orchestrator and restore that file to retry.")
                }
            } else if currentVersion > VaultSchema.currentVersion {
                // From-future schema: refuse to open rather than
                // truncate fields we don't know how to read. Caller
                // surfaces this as a fatal error.
                throw VaultError.databaseError("Vault schema version \(currentVersion) is newer than this build supports (v\(VaultSchema.currentVersion)). Update Orchestrator before unlocking.")
            }
        }
    }

    /// Snapshot `header.json` + `vault.sqlite` (plus any -journal/-wal/-shm
    /// sidecars) into timestamped siblings inside `vaultDirectory`.
    /// Returns the array of created backup paths so callers can surface
    /// them to the user. Backups never overwrite — if a same-name file
    /// somehow exists, a UUID prefix is appended.
    @discardableResult
    static func backupVault(reason: String) -> [String] {
        let fm = FileManager.default
        let stamp = isoStamp()
        let safeReason = reason
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        var created: [String] = []

        let candidates: [URL] = [vaultURL, sqliteURL]
            + ["-journal", "-wal", "-shm"].map { URL(fileURLWithPath: sqliteURL.path + $0) }

        for src in candidates {
            guard fm.fileExists(atPath: src.path) else { continue }
            let name = src.lastPathComponent
            let dst = vaultDirectory.appendingPathComponent("\(name).backup-\(stamp)-\(safeReason)")
            do {
                let target: URL = {
                    if !fm.fileExists(atPath: dst.path) { return dst }
                    let suffix = String(UUID().uuidString.prefix(6))
                    return URL(fileURLWithPath: dst.path + "." + suffix)
                }()
                try fm.copyItem(at: src, to: target)
                created.append(target.path)
            } catch {
                // Surface but don't abort the migration: not having a
                // backup for the -wal sidecar isn't fatal because the
                // main `vault.sqlite` snapshot already contains the
                // checkpointed state.
                print("VaultDatabase.backupVault: copy \(src.lastPathComponent) failed: \(error)")
            }
        }
        return created
    }

    private static func isoStamp() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime]
        return f.string(from: Date()).replacingOccurrences(of: ":", with: "")
    }

    /// Close the database
    func close() {
        if let db = db {
            sqlite3_close(db)
        }
        db = nil

        // Securely zero the encryption key before releasing
        encryptionKey?.zero()
        encryptionKey = nil
        // Same lifecycle as `encryptionKey`: a locked vault has no business
        // holding either key in RAM. Header-write paths gate on this being
        // non-nil; a missed zero here would let a "locked" vault keep
        // stamping HMACs.
        if headerHMACKey != nil {
            Self.secureZero(&headerHMACKey)
        }

        header = nil
        // Don't drag a stale migration warning across lock cycles — the
        // next unlock will either re-attempt the migration and re-set
        // this, or land in the v3 happy path and leave it nil.
        lastMigrationWarning = nil
    }

    /// Securely zero memory before releasing sensitive data
    /// Uses volatile-style semantics to prevent compiler optimization from removing the zeroing
    static func secureZero(_ data: inout Data?) {
        guard data != nil else { return }
        let count = data!.count
        data!.withUnsafeMutableBytes { ptr in
            if let baseAddress = ptr.baseAddress {
                // Zero each byte individually to prevent optimization
                // The closure boundary prevents the compiler from optimizing this away
                for i in 0..<count {
                    baseAddress.advanced(by: i).storeBytes(of: UInt8(0), as: UInt8.self)
                }
            }
        }
        data = nil
    }

    /// Lock the vault (close and clear key)
    func lock() {
        close()
    }

    /// Verify that a password is correct for the vault without fully opening it
    /// - Parameter password: The password to verify
    /// - Returns: True if the password is correct
    static func verifyPassword(_ password: String) async throws -> Bool {
        guard vaultExists() else {
            throw VaultError.databaseError("No vault exists")
        }

        // Read header
        let header = try VaultHeader.read(from: vaultURL)

        if header.keyring != nil {
            do {
                _ = try await unlockKeyed(header: header, password: password)
                return true
            } catch VaultError.wrongPassword {
                return false
            }
        }

        // Derive key from password
        let key = try await Task.detached(priority: .userInitiated) {
            try VaultCrypto.deriveKey(password: password, parameters: header.kdf)
        }.value

        // Verify by decrypting the verification token
        if let token = header.verificationToken {
            let decrypted = VaultKeys.cbc(key).open(token)
            return decrypted == VaultHeader.verificationPlaintext
        }

        // For vaults without verification token (v1), we can't verify reliably
        // Return true to maintain backwards compatibility, but this is less secure
        return true
    }

    /// Clear the `pending_push` marker and stamp `rev` on the row with
    /// `id`. Called by the VM after a successful `vaultUpsert` /
    /// `vaultDelete` response so the next pull's rev-gate knows this
    /// row is up to date with the hub. Targeted UPDATE — does NOT
    /// touch any other column, so concurrent local edits the user
    /// landed while the push was in flight survive (their bumps to
    /// title/password/… are preserved; only rev + pending_push change).
    ///
    /// Idempotent: applying twice with the same rev is a no-op-equivalent
    /// final state. If the row is absent (race with hard-delete) the
    /// UPDATE matches zero rows — not an error.
    func markPushed(id: String, rev: Int64) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }
        let sql = "UPDATE entries SET rev = ?, pending_push = 0 WHERE id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare markPushed statement")
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, rev)
        sqlite3_bind_text(statement, 2, id, -1, SQLITE_TRANSIENT)
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw VaultError.databaseError("markPushed failed (rc=\(rc)): \(msg)")
        }
    }

    /// Stamp the vault header's `lastSeenRev` to the given value and
    /// persist `header.json`. Called by `PullMerge.apply` after a
    /// successful rev-gated pull so the next pull (and the hub-
    /// side `since_rev` filter) starts from the new high-water mark.
    ///
    /// A throw mid-pull must not call this — the AC requires the header
    /// to stay at its pre-pull value so the next attempt retries from
    /// the prior rev.
    func updateHeaderLastSeenRev(_ rev: Int64) throws {
        guard var header = self.header else {
            throw VaultError.databaseError("Cannot update lastSeenRev: header not loaded")
        }
        header.lastSeenRev = rev
        try writeHeaderStampingHMAC(header)
    }

    /// Stamp a freshly-computed HMAC over the canonical bytes of `header`,
    /// then atomically write the result to disk and refresh `self.header`.
    /// This is the single chokepoint for every header write on a v3+ vault:
    /// `create` and `updateHeaderLastSeenRev` (and any future header
    /// mutation) route through here so no path can ship an unsigned header.
    ///
    /// Throws `VaultError.cryptoError` if `headerHMACKey` is nil — the
    /// vault is locked or the caller forgot to populate the cache. A
    /// locked vault has no business writing the header.
    private func writeHeaderStampingHMAC(_ header: VaultHeader) throws {
        guard let hmacKey = headerHMACKey else {
            throw VaultError.cryptoError(
                "Refusing to write header without cached HMAC key — vault is locked"
            )
        }
        let stamped = try Self.stamp(header, hmacKey: hmacKey)
        // Use Data.write so both the create path (no file yet) and the
        // re-write path (file exists; offset-0 overwrite via FileHandle is
        // the alternative) share one code path. The header is always
        // exactly `headerSize` bytes, so atomic replace is safe — `vault.sqlite`
        // is a sibling file, untouched by this write.
        let bytes = try stamped.serialize()
        try bytes.write(to: VaultDatabase.vaultURL, options: .atomic)
        self.header = stamped
    }

    /// `header` with a fresh HMAC over its canonical bytes.
    static func stamp(_ header: VaultHeader, hmacKey: Data) throws -> VaultHeader {
        var stamped = header
        stamped.headerHMAC = nil  // ensure canonical bytes exclude any stale tag
        let tag = try VaultCrypto.computeHeaderHMAC(header: stamped, hmacKey: hmacKey)
        stamped.headerHMAC = tag.base64EncodedString()
        return stamped
    }

    /// Replace the in-memory keys and header after a key switch wrote them
    /// (`VaultDatabase+Rekey`).
    func adopt(keys: VaultKeys, header: VaultHeader, hmacKey: Data) {
        encryptionKey?.zero()
        encryptionKey = keys
        Self.secureZero(&headerHMACKey)
        headerHMACKey = hmacKey
        self.header = header
    }

    /// Delete the vault files permanently
    /// - Warning: This is irreversible and will delete all stored passwords
    static func deleteVault() throws {
        let fileManager = FileManager.default

        if fileManager.fileExists(atPath: vaultURL.path) {
            try fileManager.removeItem(at: vaultURL)
        }

        if fileManager.fileExists(atPath: sqliteURL.path) {
            try fileManager.removeItem(at: sqliteURL)
        }

        // Delete SQLite journal/wal files if they exist
        for suffix in ["-journal", "-wal", "-shm"] {
            let auxURL = URL(fileURLWithPath: sqliteURL.path + suffix)
            if fileManager.fileExists(atPath: auxURL.path) {
                try? fileManager.removeItem(at: auxURL)
            }
        }
    }

    // MARK: - Group Operations

    /// Fetch all non-deleted groups
    func fetchGroups() throws -> [PasswordGroup] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "SELECT * FROM groups WHERE deleted_at IS NULL ORDER BY title;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        var groups: [PasswordGroup] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let row = extractRow(from: statement!)
            if let group = try? PasswordGroup(row: row) {
                groups.append(group)
            }
        }

        return groups
    }

    /// Insert or update a group
    func saveGroup(_ group: PasswordGroup) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let dict = group.toDictionary()
        let sql = """
            INSERT OR REPLACE INTO groups (id, title, parent_id, icon, created_at, modified_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare insert statement")
        }
        defer { sqlite3_finalize(statement) }

        bindValue(dict[PasswordGroup.Columns.id] ?? nil, to: statement!, at: 1)
        bindValue(dict[PasswordGroup.Columns.title] ?? nil, to: statement!, at: 2)
        bindValue(dict[PasswordGroup.Columns.parentId] ?? nil, to: statement!, at: 3)
        bindValue(dict[PasswordGroup.Columns.icon] ?? nil, to: statement!, at: 4)
        bindValue(dict[PasswordGroup.Columns.createdAt] ?? nil, to: statement!, at: 5)
        bindValue(dict[PasswordGroup.Columns.modifiedAt] ?? nil, to: statement!, at: 6)
        bindValue(dict[PasswordGroup.Columns.deletedAt] ?? nil, to: statement!, at: 7)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to save group")
        }
    }

    /// Delete a group (soft delete)
    func deleteGroup(_ group: PasswordGroup) throws {
        group.softDelete()
        try saveGroup(group)
    }

    // MARK: - Entry Operations

    /// Fetch all non-deleted entries
    func fetchEntries() throws -> [PasswordEntry] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "SELECT * FROM entries WHERE deleted_at IS NULL ORDER BY title;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        var entries: [PasswordEntry] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            var row = extractRow(from: statement!)

            // Secret columns stay sealed: plaintext is revealed on demand.

            if let entry = try? PasswordEntry(row: row) {
                entries.append(entry)
            }
        }

        return entries
    }

    /// Fetch every entry with an unsent local edit (`pending_push = 1`),
    /// INCLUDING soft-deleted rows — a pending soft-delete must replicate
    /// as a `vault/delete`, so the flush needs to see it. This is the
    /// read side of the pending-push retry loop; `fetchEntries()` can't
    /// serve it because it filters `deleted_at IS NULL`.
    func fetchPendingPushEntries() throws -> [PasswordEntry] {
        try fetchEntryRows("SELECT * FROM entries WHERE pending_push = 1;")
    }

    /// Every entry, soft-deleted ones included — what seeding an empty
    /// hub store copies (`PasswordManagerViewModel.seedLink`), so a
    /// deletion reaches the other device as a tombstone.
    func fetchAllEntriesIncludingDeleted() throws -> [PasswordEntry] {
        try fetchEntryRows("SELECT * FROM entries;")
    }

    private func fetchEntryRows(_ sql: String) throws -> [PasswordEntry] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        var entries: [PasswordEntry] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            var row = extractRow(from: statement!)

            // Secret columns stay sealed: plaintext is revealed on demand.

            if let entry = try? PasswordEntry(row: row) {
                entries.append(entry)
            }
        }

        return entries
    }

    /// Fetch entries for a specific group
    func fetchEntries(inGroup groupId: String) throws -> [PasswordEntry] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "SELECT * FROM entries WHERE group_id = ? AND deleted_at IS NULL ORDER BY title;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, groupId, -1, SQLITE_TRANSIENT)

        var entries: [PasswordEntry] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            var row = extractRow(from: statement!)

            // Secret columns stay sealed: plaintext is revealed on demand.

            if let entry = try? PasswordEntry(row: row) {
                entries.append(entry)
            }
        }

        return entries
    }

    /// Where a `saveEntry` call came from. Controls whether the
    /// `pending_push` marker on the row is stamped to 1 (a local mutation
    /// that still needs to ride the wire to the hub) or left at
    /// whatever the caller put on the entry (the pull-merge writeback
    /// path, where the row's rev / pending_push are explicitly managed).
    enum SaveOrigin {
        /// Default: a local edit. `pending_push` is stamped to 1 on
        /// every write through this path so the next push attempt
        /// covers the change. Cleared by `markPushed(id:rev:)` after a
        /// successful hub response.
        case localEdit
        /// A row produced by `PullMerge.apply`. The row's `rev` field
        /// holds the server-assigned rev; `pending_push` MUST stay at
        /// whatever the caller set (typically 0 — server merges don't
        /// produce a push obligation). Without this distinction every
        /// successful pull would unconditionally re-flag every row as
        /// pending-push, causing a self-induced push storm.
        case serverMerge
    }

    /// Insert or update an entry. Defaults to `.localEdit` semantics so
    /// every UI-driven save / soft-delete is automatically marked
    /// `pending_push = 1`; the merge layer overrides this with
    /// `.serverMerge` when it writes a row that came FROM the server.
    func saveEntry(_ entry: PasswordEntry, origin: SaveOrigin = .localEdit) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        // The local-edit path is the chokepoint where the
        // pending_push marker gets set. Mutating the in-memory entry
        // here means subsequent reads (loadData → fetchEntries) see
        // the marker without a re-read round-trip. The merge path
        // leaves the caller's value alone so it can stamp `false`.
        if origin == .localEdit {
            entry.pendingPush = true
        }
        var dict = entry.toDictionary()

        // Secret columns arrive sealed (the model never holds plaintext).

        // Upsert, never `INSERT OR REPLACE`: REPLACE deletes the old row
        // first, and with `foreign_keys = ON` that fires the
        // `custom_fields ... ON DELETE CASCADE` — every re-save (edit,
        // copy → markUsed, share toggle, server merge) wiped the entry's
        // custom fields, and the next push carried the empty set upstream.
        let sql = """
            INSERT INTO entries
            (id, group_id, title, username, password, url, notes, totp_secret, totp_period, totp_digits, icon, created_at, modified_at, deleted_at, favorite, last_used_at, tags_json, shared_with_orchestrator, rev, pending_push, kind)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                group_id = excluded.group_id, title = excluded.title,
                username = excluded.username, password = excluded.password,
                url = excluded.url, notes = excluded.notes,
                totp_secret = excluded.totp_secret, totp_period = excluded.totp_period,
                totp_digits = excluded.totp_digits, icon = excluded.icon,
                created_at = excluded.created_at, modified_at = excluded.modified_at,
                deleted_at = excluded.deleted_at, favorite = excluded.favorite,
                last_used_at = excluded.last_used_at, tags_json = excluded.tags_json,
                shared_with_orchestrator = excluded.shared_with_orchestrator,
                rev = excluded.rev, pending_push = excluded.pending_push,
                kind = excluded.kind;
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare insert statement")
        }
        defer { sqlite3_finalize(statement) }

        bindValue(dict[PasswordEntry.Columns.id] ?? nil, to: statement!, at: 1)
        // group_id schema is `TEXT NOT NULL` (legacy from when groups
        // were first-class). We don't use groups any more, but binding
        // nil here violates the NOT NULL constraint and silently aborts
        // the row — bind an empty string instead. Schema migration to
        // drop the column is a follow-up.
        bindValue("" as String, to: statement!, at: 2)
        bindValue(dict[PasswordEntry.Columns.title] ?? nil, to: statement!, at: 3)
        bindValue(dict[PasswordEntry.Columns.username] ?? nil, to: statement!, at: 4)
        bindValue(dict[PasswordEntry.Columns.password] ?? nil, to: statement!, at: 5)
        bindValue(dict[PasswordEntry.Columns.url] ?? nil, to: statement!, at: 6)
        bindValue(dict[PasswordEntry.Columns.notes] ?? nil, to: statement!, at: 7)
        bindValue(dict[PasswordEntry.Columns.totpSecret] ?? nil, to: statement!, at: 8)
        bindValue(dict[PasswordEntry.Columns.totpPeriod] ?? nil, to: statement!, at: 9)
        bindValue(dict[PasswordEntry.Columns.totpDigits] ?? nil, to: statement!, at: 10)
        bindValue(dict[PasswordEntry.Columns.icon] ?? nil, to: statement!, at: 11)
        bindValue(dict[PasswordEntry.Columns.createdAt] ?? nil, to: statement!, at: 12)
        bindValue(dict[PasswordEntry.Columns.modifiedAt] ?? nil, to: statement!, at: 13)
        bindValue(dict[PasswordEntry.Columns.deletedAt] ?? nil, to: statement!, at: 14)
        bindValue(dict[PasswordEntry.Columns.favorite] ?? nil, to: statement!, at: 15)
        bindValue(dict[PasswordEntry.Columns.lastUsedAt] ?? nil, to: statement!, at: 16)
        bindValue(dict[PasswordEntry.Columns.tagsJSON] ?? nil, to: statement!, at: 17)
        bindValue(dict[PasswordEntry.Columns.sharedWithOrchestrator] ?? nil, to: statement!, at: 18)
        // rev / pending_push must be bound on every upsert — the update
        // rewrites every column, so omitting them would reset
        // the columns to their schema defaults (0/0) on every local save.
        // PRD_20 TASK_2 binds these from the entry's in-memory model so the
        // merge layer's `entry.rev = server.rev` stamp survives the write.
        // TASK_3 will layer pending_push semantics on top.
        bindValue(dict[PasswordEntry.Columns.rev] ?? nil, to: statement!, at: 19)
        bindValue(dict[PasswordEntry.Columns.pendingPush] ?? nil, to: statement!, at: 20)
        bindValue(dict[PasswordEntry.Columns.kind] ?? nil, to: statement!, at: 21)

        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw VaultError.databaseError("Failed to save entry (rc=\(rc)): \(msg)")
        }
    }

    /// Delete an entry (soft delete)
    func deleteEntry(_ entry: PasswordEntry) throws {
        entry.softDelete()
        try saveEntry(entry)
    }

    /// Hard delete an entry
    func hardDeleteEntry(_ entry: PasswordEntry) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "DELETE FROM entries WHERE id = ?;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare delete statement")
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, entry.id, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to delete entry")
        }
    }

    // MARK: - Custom Field Operations

    /// Fetch all non-deleted custom fields
    func fetchCustomFields() throws -> [CustomField] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "SELECT * FROM custom_fields WHERE deleted_at IS NULL ORDER BY created_at, field_key;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        var fields: [CustomField] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            var row = extractRow(from: statement!)

            // The value stays sealed: plaintext is revealed on demand.

            if let field = try? CustomField(row: row) {
                fields.append(field)
            }
        }

        return fields
    }

    /// Fetch custom fields for a specific entry
    func fetchCustomFields(forEntry entryId: String) throws -> [CustomField] {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "SELECT * FROM custom_fields WHERE entry_id = ? AND deleted_at IS NULL ORDER BY created_at, field_key;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare statement")
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, entryId, -1, SQLITE_TRANSIENT)

        var fields: [CustomField] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            var row = extractRow(from: statement!)

            // The value stays sealed: plaintext is revealed on demand.

            if let field = try? CustomField(row: row) {
                fields.append(field)
            }
        }

        return fields
    }

    /// Insert or update a custom field
    func saveCustomField(_ field: CustomField) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        var dict = field.toDictionary()

        // Secret columns arrive sealed (the model never holds plaintext).

        let sql = """
            INSERT OR REPLACE INTO custom_fields
            (id, entry_id, field_key, field_value, created_at, modified_at, deleted_at, is_protected)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare insert statement")
        }
        defer { sqlite3_finalize(statement) }

        bindValue(dict[CustomField.Columns.id] ?? nil, to: statement!, at: 1)
        bindValue(dict[CustomField.Columns.entryId] ?? nil, to: statement!, at: 2)
        bindValue(dict[CustomField.Columns.key] ?? nil, to: statement!, at: 3)
        bindValue(dict[CustomField.Columns.value] ?? nil, to: statement!, at: 4)
        bindValue(dict[CustomField.Columns.createdAt] ?? nil, to: statement!, at: 5)
        bindValue(dict[CustomField.Columns.modifiedAt] ?? nil, to: statement!, at: 6)
        bindValue(dict[CustomField.Columns.deletedAt] ?? nil, to: statement!, at: 7)
        bindValue(dict[CustomField.Columns.isProtected] ?? nil, to: statement!, at: 8)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to save custom field")
        }
    }

    /// Delete a custom field (soft delete)
    func deleteCustomField(_ field: CustomField) throws {
        field.softDelete()
        try saveCustomField(field)
    }

    /// Hard delete a custom field
    func hardDeleteCustomField(_ field: CustomField) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "DELETE FROM custom_fields WHERE id = ?;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare delete statement")
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, field.id, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to delete custom field")
        }
    }

    /// Delete all custom fields for an entry (hard delete)
    func deleteCustomFieldsForEntry(_ entryId: String) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        let sql = "DELETE FROM custom_fields WHERE entry_id = ?;"
        var statement: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw VaultError.databaseError("Failed to prepare delete statement")
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, entryId, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw VaultError.databaseError("Failed to delete custom fields")
        }
    }

    // MARK: - Encryption Helpers

    /// Seal a field in the vault's current format (`VaultKeys.seal`).
    static func encryptField(_ value: String?, key: VaultKeys) -> String? {
        key.seal(value)
    }

    /// Open a field of either generation (`VaultKeys.open`).
    static func decryptField(_ value: String?, key: VaultKeys) -> String? {
        key.open(value)
    }

    // MARK: - SQLite Helpers

    func execute(_ sql: String) throws {
        guard let db = db else { throw VaultError.databaseError("Database not open") }

        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)

        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "Unknown error"
            sqlite3_free(errorMessage)
            throw VaultError.databaseError("SQL execution failed: \(message)")
        }
    }

    func extractRow(from statement: OpaquePointer) -> [String: Any] {
        var row: [String: Any] = [:]
        let columnCount = sqlite3_column_count(statement)

        for i in 0..<columnCount {
            let columnName = String(cString: sqlite3_column_name(statement, i))
            let columnType = sqlite3_column_type(statement, i)

            switch columnType {
            case SQLITE_INTEGER:
                row[columnName] = Int(sqlite3_column_int64(statement, i))
            case SQLITE_FLOAT:
                row[columnName] = sqlite3_column_double(statement, i)
            case SQLITE_TEXT:
                if let text = sqlite3_column_text(statement, i) {
                    row[columnName] = String(cString: text)
                }
            case SQLITE_BLOB:
                if let blob = sqlite3_column_blob(statement, i) {
                    let length = sqlite3_column_bytes(statement, i)
                    row[columnName] = Data(bytes: blob, count: Int(length))
                }
            case SQLITE_NULL:
                break  // Leave as nil
            default:
                break
            }
        }

        return row
    }

    func bindValue(_ value: Any?, to statement: OpaquePointer, at index: Int32) {
        guard let value = value else {
            sqlite3_bind_null(statement, index)
            return
        }

        switch value {
        case let string as String:
            sqlite3_bind_text(statement, index, string, -1, SQLITE_TRANSIENT)
        case let int as Int:
            sqlite3_bind_int64(statement, index, Int64(int))
        case let int64 as Int64:
            sqlite3_bind_int64(statement, index, int64)
        case let double as Double:
            sqlite3_bind_double(statement, index, double)
        case let data as Data:
            _ = data.withUnsafeBytes { ptr in
                sqlite3_bind_blob(statement, index, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
            }
        default:
            sqlite3_bind_null(statement, index)
        }
    }
}

// MARK: - SQLite Constants

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
