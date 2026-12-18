#if os(macOS)
import AppKit
#endif
import Combine
import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// ObservableObject driving the password manager UI. Local CRUD goes
/// through `VaultDatabase` directly; replication to the phone link's hub
/// store is fire-and-forget, so the UI never waits on the network for a save.
///
/// Sync (`VaultSyncChannel`: the hub in-process on the Mac, the Mac over the
/// network on the phone):
///   - `unlock(...)` triggers a background `pullFromLink()` after the local
///     DB is open. Hub entries decrypted with the same vault key are written
///     into local SQLite (server-wins by `rev`).
///   - Every CRUD method enqueues a replicate Task after the local write so
///     the UI stays responsive.
///   - The VM subscribes to the channel's `vaultEvents` once. Another
///     device's `entry_updated` / `entry_deleted` / `salt_updated` triggers a
///     re-pull on the main actor.
///   - An empty hub (no salt) next to an existing local vault is seeded from
///     it (`seedLink`) — how the Mac fills a fresh hub store.
@MainActor
public final class PasswordManagerViewModel: ObservableObject {
    // MARK: - Vault State

    var database = VaultDatabase()

    /// The sync channel injected by the app. Optional because the local-only
    /// path must keep working — every call site is a no-op when nil.
    var sync: VaultSyncChannel?
    private var eventsTask: Task<Void, Never>?

    private let biometricManager = BiometricAuthManager.shared

    @Published public var isUnlocked: Bool = false

    public var vaultExists: Bool {
        VaultDatabase.vaultExists()
    }

    /// Whether a vault is on disk, from any isolation domain.
    public nonisolated static var localVaultExists: Bool {
        VaultDatabase.vaultExists()
    }

    // MARK: - Biometric State

    public var isBiometricsAvailable: Bool {
        biometricManager.isAvailable
    }

    public var isBiometricsEnabled: Bool {
        biometricManager.isEnabled
    }

    // MARK: - Data State

    /// The logins: what the Passwords list, search, dashboard, extension
    /// fill and env sets see. Age keys and recipients are vault items of
    /// their own kinds, kept apart below.
    @Published public private(set) var allEntries: [PasswordEntry] = []
    /// Age key pairs (`PasswordEntry.Kind.ageIdentity`), by name.
    @Published public private(set) var ageIdentities: [PasswordEntry] = []
    /// Saved age recipients (`.ageRecipient`), by name.
    @Published public private(set) var ageRecipients: [PasswordEntry] = []
    /// A file the age viewer decrypted into memory; nil when none is open.
    /// Cleared on lock. (`PasswordManagerViewModel+Age`)
    @Published public var ageOpenFile: AgeOpenedFile?
    /// Every live vault item, any kind: what sync merges against.
    var vaultItems: [PasswordEntry] { allEntries + ageIdentities + ageRecipients }

    public var filteredEntries: [PasswordEntry] {
        // Token-AND search. Each whitespace-separated token must appear
        // somewhere in the entry's searchable fields (title / username /
        // url / notes), case-insensitive. So `ana example` matches an
        // entry titled "example.com" with username "ana@…"
        // because both tokens find a home across the two fields.
        let tokens = searchText
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return allEntries }
        return allEntries.filter { entry in
            // Index fields only: notes are a secret field (sealed in memory).
            let haystack = "\(entry.title) \(entry.username) \(entry.url)".lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }

    // MARK: - UI State

    @Published public var searchText: String = ""
    @Published public var selectedEntryID: String?
    @Published public var isEditing: Bool = false
    @Published public var errorMessage: String?
    @Published public var isCreatingVault: Bool = false
    @Published public var showTouchIDPrompt: Bool = false
    /// PRD_21 TASK_4: non-blocking warning surfaced after a v2 → v3
    /// migration write failed. The unlock itself still succeeded — the
    /// vault stayed at v2 on disk and the next unlock will retry the
    /// migration. Set by `VaultDatabase.open` indirectly via the
    /// viewmodel's unlock catch path. Nil after a successful migration or
    /// when no migration was attempted.
    @Published public var headerMigrationWarning: String?

    /// Why the vault is locked or couldn't switch key, for the unlock
    /// screen: on the phone, "your Mac changed this vault's key, unlock to
    /// switch" (`PasswordManagerViewModel+VaultKey`). Cleared by an unlock
    /// that switches.
    @Published public var vaultKeyNotice: String?
    /// A key switch is running (re-sealing every value).
    @Published public internal(set) var vaultKeyChangeRunning = false
    /// The hub key id a phone tried to switch to and couldn't, so a pull
    /// doesn't lock it again for the same key.
    var failedFollowKeyID: String?

    /// Result of probing the link for an existing remote vault before the
    /// user creates a local one. `nil` while the probe is in flight (or
    /// before it has run); the sidebar shows a loading placeholder until
    /// this is set. Reset to `nil` on `forceCreateNewVaultLocally` so the
    /// "create instead" path can return to the probing state if the user
    /// backs out.
    @Published public var remoteProbe: RemoteVaultProbe?

    /// True when the user explicitly chose "Create new vault" from the
    /// connect-remote screen. Sticks until the local vault is created (or
    /// the user reloads the tab). The sidebar uses this to override the
    /// `.remoteHasVault` branch when the user wants to ignore the server's
    /// data.
    @Published public var forceLocalCreate: Bool = false

    /// Current selection resolved against `allEntries`. Driven by the sidebar
    /// list selection; set to nil to clear the detail pane.
    public var selectedEntry: PasswordEntry? {
        guard let id = selectedEntryID else { return nil }
        return allEntries.first { $0.id == id }
    }

    private(set) var pendingPasswordForTouchID: String?

    // MARK: - Auto-lock

    /// UserDefaults key (namespaced per platform) for storing the timestamp
    /// at which the app entered the background. On launch we use this to
    /// decide whether the 5-minute timeout would have already elapsed while
    /// the app was killed — in which case we require a password (no Touch ID
    /// shortcut). The Mac and iOS apps use distinct UserDefaults suites in
    /// practice, but namespacing the keys avoids any cross-platform
    /// collision if a vault directory ends up shared via iCloud later.
    #if os(iOS)
    static let lastBackgroundKey = "OrchestratoriOSPasswordVaultLastBackground"
    #else
    static let lastBackgroundKey = "OrchestratorPasswordVaultLastBackground"
    #endif

    /// Auto-lock interval: 5 minutes after the app loses focus.
    static let autoLockInterval: TimeInterval = 5 * 60

    /// True when the previous session ended with the app killed during the
    /// auto-lock window. Cleared after the next successful unlock.
    @Published public private(set) var requirePasswordNextUnlock: Bool = false

    private var autoLockTask: Task<Void, Never>?
    private var resignObserver: NSObjectProtocol?
    private var becomeObserver: NSObjectProtocol?

    // MARK: - Initialization

    public init() {
        evaluateRequirePasswordNextUnlock()
        #if os(macOS)
        installFocusObservers()
        #endif
        // On iOS the host app installs its own UIScene observers and calls
        // `handleAppDidResignActive()` / `handleAppDidBecomeActive()` because
        // UIScene notifications are only reliable when posted on the main
        // queue from a SwiftUI scene phase observer.
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        if let becomeObserver {
            NotificationCenter.default.removeObserver(becomeObserver)
        }
        eventsTask?.cancel()
    }

    /// Inject the sync channel. Subscribes to its event stream so another
    /// device's changes propagate into local state. Call once: the stream
    /// has a single consumer.
    public func attachSync(_ channel: VaultSyncChannel) {
        self.sync = channel
        eventsTask?.cancel()
        let stream = channel.vaultEvents
        eventsTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handleLinkEvent(event)
            }
        }
    }

    private func handleLinkEvent(_ event: VaultEvent) async {
        guard isUnlocked else { return }
        switch event {
        case .entryUpdated, .entryDeleted, .saltUpdated:
            // Re-pull from `lastSeenRev`: only what changed comes back.
            await pullFromLink()
        case .attachmentUpdated, .attachmentDeleted:
            await syncAttachments()
        case .unknown:
            break
        }
    }

    #if os(macOS)
    private func installFocusObservers() {
        let center = NotificationCenter.default
        resignObserver = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleAppDidResignActive() }
        }
        becomeObserver = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleAppDidBecomeActive() }
        }
    }
    #endif

    /// Called by the host app when the process loses focus / enters
    /// background. On macOS this is wired to NSApplication; on iOS to
    /// UIScene's didEnterBackground notification (or the SwiftUI scenePhase).
    /// `public` so the iOS host app can call it directly.
    public func handleAppDidResignActive() {
        UserDefaults.standard.set(Date(), forKey: Self.lastBackgroundKey)
        guard isUnlocked else { return }
        autoLockTask?.cancel()
        autoLockTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.autoLockInterval * 1_000_000_000))
            if Task.isCancelled { return }
            await MainActor.run { self?.lock() }
        }
    }

    /// Called by the host app when the process becomes active. See
    /// `handleAppDidResignActive` for platform wiring notes.
    public func handleAppDidBecomeActive() {
        autoLockTask?.cancel()
        autoLockTask = nil
        UserDefaults.standard.removeObject(forKey: Self.lastBackgroundKey)
    }

    private func evaluateRequirePasswordNextUnlock() {
        guard let last = UserDefaults.standard.object(forKey: Self.lastBackgroundKey) as? Date else {
            requirePasswordNextUnlock = false
            return
        }
        requirePasswordNextUnlock = Date().timeIntervalSince(last) > Self.autoLockInterval
    }

    // MARK: - Vault Creation

    public func createVault(password: String) async throws {
        do {
            try await database.create(password: password)
            self.isUnlocked = true
            self.isCreatingVault = false
            self.errorMessage = nil
            try loadData()
            // Register the brand-new vault on the link: push the KDF
            // salt so the other device derives the same key. The entries
            // list is empty, so no replication is needed yet.
            if let sync, let header = self.database.header {
                let saltB64 = header.kdf.salt.base64EncodedString()
                let keyring = VaultKeyring.info(of: header)
                Task { _ = try? await sync.setSalt(saltB64, baseRev: nil, keyring: keyring) }
            }
        } catch {
            throw PasswordManagerError.createFailed(error.localizedDescription)
        }
    }

    public func deleteVault(password: String) async throws {
        let isValid = try await VaultDatabase.verifyPassword(password)
        guard isValid else {
            throw PasswordManagerError.unlockFailed("Incorrect password")
        }

        database.close()
        disableBiometrics()
        try VaultDatabase.deleteVault()

        self.isUnlocked = false
        self.allEntries = []
        self.selectedEntryID = nil
        self.isEditing = false
        self.searchText = ""
    }

    // MARK: - Vault Operations

    /// Unlock the vault with a master password. After the local DB is open
    /// we kick off a background pull from the link so peer changes land
    /// without blocking the UI.
    public func unlock(password: String, offerTouchID: Bool = true) async throws {
        do {
            try await database.open(password: password)

            self.isUnlocked = true
            self.errorMessage = nil
            self.requirePasswordNextUnlock = false
            // PRD_21 TASK_4: propagate any v2 → v3 migration write failure
            // the database recorded during open. Nil means migration
            // succeeded (or wasn't attempted). The UI surfaces this as a
            // non-blocking banner — unlock still proceeded.
            self.headerMigrationWarning = database.lastMigrationWarning

            if offerTouchID && isBiometricsAvailable && !isBiometricsEnabled {
                self.pendingPasswordForTouchID = password
                self.showTouchIDPrompt = true
            }

            try loadData()

            // Background: follow or lead a key change, then pull from the
            // link — server-wins by `rev` for any entry the hub knows about
            // that we don't or whose `rev` is newer than the local copy.
            // Doesn't block unlock.
            Task { [weak self] in await self?.afterUnlock(password: password) }
        } catch VaultError.headerTamperedError {
            // PRD_21 US-1/US-2: tamper produces a distinct error so the UI
            // can render the fixed message with no retry affordance.
            // Falls through both unlock entry points (password + biometric)
            // because the biometric variant routes through this `unlock`.
            throw PasswordManagerError.headerTampered
        } catch let error as VaultError {
            throw PasswordManagerError.unlockFailed(error.localizedDescription)
        } catch {
            throw PasswordManagerError.unlockFailed(error.localizedDescription)
        }
    }

    public func unlockWithBiometrics() async throws {
        let password = try await biometricManager.authenticate()
        // The biometric path delegates to `unlock(password:)`, so the tamper
        // error already maps to `PasswordManagerError.headerTampered` there —
        // no separate catch needed here. A tampered v3 vault produces the
        // same error whether the password came from the user or Keychain.
        try await unlock(password: password, offerTouchID: false)
    }

    public func enableBiometrics(password: String) throws {
        try biometricManager.enable(password: password)
    }

    public func disableBiometrics() {
        biometricManager.disable()
    }

    public func confirmEnableTouchID() {
        guard let password = pendingPasswordForTouchID else { return }
        do {
            try enableBiometrics(password: password)
        } catch {
            errorMessage = "Failed to enable Touch ID: \(error.localizedDescription)"
        }
        pendingPasswordForTouchID = nil
        showTouchIDPrompt = false
    }

    public func dismissTouchIDPrompt() {
        pendingPasswordForTouchID = nil
        showTouchIDPrompt = false
    }

    public func lock() {
        autoLockTask?.cancel()
        autoLockTask = nil
        database.lock()
        isUnlocked = false
        allEntries = []
        ageIdentities = []
        ageRecipients = []
        ageOpenFile = nil
        selectedEntryID = nil
        isEditing = false
        searchText = ""
        passwordHealthCache = [:]
        headerMigrationWarning = nil
        SecureClipboard.shared.clear()
    }

    // MARK: - Data Loading

    /// Load all entries from the local vault database.
    func loadData() throws {
        var entries = try database.fetchEntries()

        // Hydrate custom fields and attachment metadata onto each entry
        let attachments = (try? database.fetchAttachmentsByEntry()) ?? [:]
        for entry in entries {
            if let fields = try? database.fetchCustomFields(forEntry: entry.id) {
                entry.customFields = fields
            }
            entry.attachments = attachments[entry.id] ?? []
            entry.attachmentCount = entry.attachments.count
        }

        entries.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let logins = entries.filter { $0.kind == .login }
        computePasswordHealth(logins)
        self.allEntries = logins
        self.ageIdentities = entries.filter { $0.kind == .ageIdentity }
        self.ageRecipients = entries.filter { $0.kind == .ageRecipient }
    }

    // MARK: - Entry Operations

    @discardableResult
    public func createEntry() -> PasswordEntry {
        let entry = PasswordEntry(title: "New Entry")

        do {
            try database.saveEntry(entry)
            try loadData()
            self.selectedEntryID = entry.id
            self.isEditing = true
            replicateUpsert(entry)
        } catch {
            self.errorMessage = error.localizedDescription
        }

        return entry
    }

    public func saveEntry(_ entry: PasswordEntry) {
        entry.touch()
        do {
            try database.saveEntry(entry)
            try loadData()
            replicateUpsert(entry)
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    public func saveCustomField(_ field: CustomField) {
        field.touch()
        do {
            try database.saveCustomField(field)
            try loadData()
            // Custom-field changes ride with their owning entry on the
            // wire (bundled as encrypted JSON), so
            // re-replicate the entry rather than the field alone.
            if let parent = allEntries.first(where: { $0.id == field.entryId }) {
                replicateUpsert(parent)
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    public func deleteCustomField(_ field: CustomField) {
        do {
            try database.deleteCustomField(field)
            try loadData()
            if let parent = allEntries.first(where: { $0.id == field.entryId }) {
                replicateUpsert(parent)
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Stamp `lastUsedAt = now` and persist. Called from copy buttons in
    /// the detail views; intentionally does NOT bump `modifiedAt`
    /// (editing and using are independent), so peers don't see a fake
    /// edit pulse every time the user reads a password.
    public func markUsed(_ entry: PasswordEntry) {
        entry.lastUsedAt = Date()
        do {
            try database.saveEntry(entry)
            try loadData()
            replicateUpsert(entry)
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Flip the favorite flag and persist. Convenience wrapper so the UI
    /// doesn't have to mutate the entry directly and call `saveEntry`.
    public func toggleFavorite(_ entry: PasswordEntry) {
        entry.favorite.toggle()
        saveEntry(entry)
    }

    public func deleteEntry(_ entry: PasswordEntry) {
        if selectedEntryID == entry.id {
            selectedEntryID = nil
        }

        do {
            try database.deleteEntry(entry)
            try loadData()
            replicateDelete(id: entry.id)
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Link replication

    /// Readable so a test can wait for a seed another pull started.
    private(set) var isSeeding = false
    /// `syncAttachments` coalescing: one pass at a time, rerun once if
    /// asked again meanwhile.
    var attachmentSyncRunning = false
    /// Dashboard health per password ciphertext (never plaintext), so a
    /// reload decrypts only passwords it hasn't measured. Cleared on lock.
    var passwordHealthCache: [String: PasswordHealth] = [:]
    var attachmentSyncAgain = false

    /// Throttle stamp for `pushPendingEntries()` so event-driven pull
    /// bursts don't fan one stuck row out into N duplicate upserts.
    var lastPendingFlushAt: Date?

    /// Re-push every row still flagged `pending_push = 1`.
    ///
    /// `replicateUpsert` / `replicateDelete` are fire-and-forget: when a
    /// push fails (Mac unreachable, app suspended mid-Task) the row keeps
    /// `pending_push = 1` but nothing ever retried it — rows sat unsynced
    /// forever unless the user happened to re-edit them (observed in the
    /// field: 41 entries stuck since June 2026). This is the retry loop.
    /// Called from the tail of every successful `pullFromLink()` (which
    /// itself runs at unlock and on every vault event, i.e. exactly when
    /// the link is provably reachable). Soft-deleted pending rows
    /// replicate as deletes; live rows as upserts. `handlePushSuccess`
    /// clears the flag per row on ack.
    public func pushPendingEntries() {
        guard sync != nil, database.encryptionKey != nil, isUnlocked else { return }
        if let last = lastPendingFlushAt, Date().timeIntervalSince(last) < 10 { return }
        let pending = (try? database.fetchPendingPushEntries()) ?? []
        guard !pending.isEmpty else { return }
        lastPendingFlushAt = Date()
        Log.info("pushPendingEntries: retrying \(pending.count) pending row(s)")
        for entry in pending {
            if entry.deletedAt != nil {
                replicateDelete(id: entry.id)
            } else {
                replicateUpsert(entry)
            }
        }
    }

    /// Derive the `sinceRev` argument for `vaultList(sinceRev:)` from the
    /// current vault header. A missing header or one with no stamped
    /// `lastSeenRev` both map to `nil` (unfiltered). A stamped value passes
    /// through unchanged (`0` ≡ unfiltered at the hub).
    nonisolated static func pullSinceRev(header: VaultHeader?) -> Int64? {
        header?.lastSeenRev
    }

    /// Fetch every entry the server knows about and merge into local SQLite
    /// using the rev-gated `PullMerge` (PRD_20 TASK_2). Server wins per
    /// entry only when `server.rev > local.rev`; equal-or-lower revs are
    /// full no-ops (no decrypt, no write). After a clean loop, the vault
    /// header's `lastSeenRev` is stamped to the response's `rev` so the
    /// next pull starts from the new high-water mark. A throw mid-loop
    /// intentionally leaves the header unchanged — the next attempt retries
    /// from the prior rev.
    ///
    /// An empty hub (no salt) means the hub store is new: the Mac seeds it
    /// from its vault (`seedLink`); the phone waits for the Mac to.
    public func pullFromLink() async {
        guard let sync, let key = database.encryptionKey, isUnlocked else { return }
        if let salt = try? await sync.getSalt() {
            if salt.salt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if sync.seedsEmptyHub {
                    await seedLink(sync, key: key)
                    await syncAttachments()
                }
                return
            }
            // The hub's rows are sealed under another key than ours: the
            // Mac republishes its own, a phone stops until it switches.
            if (salt.keyring?.keyID ?? "") != database.keyID {
                guard await reconcileHubKey(sync) else { return }
            }
        }
        let result: VaultListResult
        do {
            result = try await sync.vaultList(sinceRev: Self.pullSinceRev(header: database.header))
        } catch {
            // Connection problems show in the link's status; there's no UI
            // value to a per-pull error here.
            return
        }

        // Snapshot the in-memory `allEntries` once so the sink's localRev
        // lookup is consistent across the merge loop. Reading from
        // `allEntries` (rather than re-fetching) matches the prior
        // implementation — `loadData()` ran at unlock and after every CRUD.
        let existingByID = Dictionary(vaultItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let sink = makeMergeSink(existingByID: existingByID, key: key)
        let stats: PullMerge.Stats
        do {
            stats = try PullMerge.apply(result: result, sink: sink)
        } catch {
            // Mid-loop throw: AC requires header.lastSeenRev to be
            // unchanged so the next pull retries from the prior rev.
            // Re-hydrate so any partial writes are reflected in the UI.
            Log.info("pullFromLink: merge threw mid-loop, leaving lastSeenRev unchanged: \(error)")
            try? loadData()
            return
        }

        // Header stamp only on the clean path.
        do {
            try database.updateHeaderLastSeenRev(result.rev)
        } catch {
            Log.info("pullFromLink: failed to persist lastSeenRev=\(result.rev): \(error)")
        }

        if stats.written > 0 || stats.tombstoned > 0 {
            try? loadData()
        }

        // The pull round-tripped cleanly, so the link is provably
        // reachable right now — best moment to retry any rows whose
        // earlier fire-and-forget push never landed.
        pushPendingEntries()
        // Then files: upload pending ones, download what's new.
        await syncAttachments()
    }

    /// Fill an empty hub from this vault: the salt (lifting the hub's rev
    /// counter above every rev this vault already holds, so a device that
    /// synced through the old bridge still sees every seeded row as newer),
    /// then every entry — tombstones too — stamping each local row with the
    /// rev the hub gave it. Rows that fail stay `pending_push` for the next
    /// retry. One `loadData` at the end, not one per row.
    func seedLink(_ sync: VaultSyncChannel, key: VaultKeys) async {
        // Unlock and a vault event can both find the hub empty; seed once.
        guard !isSeeding, let salt = database.header?.kdf.salt else { return }
        isSeeding = true
        defer { isSeeding = false }
        let entries = (try? database.fetchAllEntriesIncludingDeleted()) ?? []
        let baseRev = max(entries.map(\.rev).max() ?? 0, database.header?.lastSeenRev ?? 0)
        do {
            _ = try await sync.setSalt(salt.base64EncodedString(), baseRev: baseRev,
                                       keyring: database.header.flatMap(VaultKeyring.info(of:)))
        } catch {
            Log.info("seedLink: set_salt failed: \(error)")
            return
        }
        var pushed = 0
        var failed = 0
        var lastRev: Int64 = 0
        for entry in entries {
            let fields = (try? database.fetchCustomFields(forEntry: entry.id)) ?? []
            let wire = VaultEntryCodec.encryptForUpload(entry, fields: fields, key: key)
            do {
                let result = try await sync.vaultUpsert(wire)
                try database.markPushed(id: entry.id, rev: result.rev)
                lastRev = max(lastRev, result.rev)
                pushed += 1
            } catch {
                failed += 1
                Log.info("seedLink: \(entry.id) failed: \(error)")
            }
        }
        if failed == 0, lastRev > 0 {
            try? database.updateHeaderLastSeenRev(lastRev)
        }
        Log.info("seedLink: seeded \(pushed) entr\(pushed == 1 ? "y" : "ies") (\(failed) failed) from base rev \(baseRev)")
        try? loadData()
    }

    /// Wire the `PullMerge.Sink` against the live `VaultDatabase` and the
    /// production `VaultEntryCodec` decryptor. Extracted so tests can
    /// build a fake sink with a counting decryptor without a channel.
    private func makeMergeSink(
        existingByID: [String: PasswordEntry],
        key: VaultKeys
    ) -> PullMerge.Sink {
        PullMerge.Sink(
            isPendingPush: { id in
                existingByID[id]?.pendingPush ?? false
            },
            localRev: { id in
                existingByID[id]?.rev ?? 0
            },
            decrypt: { wire in
                VaultEntryCodec.decryptFromServer(wire, key: key)
            },
            writeLive: { [database] entry, fields, rev in
                entry.rev = rev
                // Explicitly clear pendingPush — this row just came
                // FROM the server, it isn't a local mutation. The
                // `.serverMerge` origin on saveEntry guarantees the
                // local-edit chokepoint won't re-flip it back to 1.
                entry.pendingPush = false
                try database.saveEntry(entry, origin: .serverMerge)
                // Replace custom fields wholesale to match server's
                // bundled shape; per-field merges would need rev
                // tracking we don't have on the local side yet.
                try database.deleteCustomFieldsForEntry(entry.id)
                for f in fields {
                    try database.saveCustomField(f)
                }
            },
            applyTombstone: { [database] id, rev in
                // Tombstone semantics: if the row exists locally, soft-
                // delete it and stamp the new rev. If the id is unknown,
                // materialise an empty soft-deleted shell so the tombstone
                // is durable and the next push won't re-create the row.
                // The shell carries minimal metadata — title/password are
                // empty strings, modifiedAt = now — because we never had
                // the decrypted body and never will (server already
                // tombstoned it).
                let local = existingByID[id]
                let entry = local ?? PasswordEntry(id: id)
                entry.softDelete()
                entry.rev = rev
                entry.pendingPush = false
                try database.saveEntry(entry, origin: .serverMerge)
            }
        )
    }

    // MARK: - Remote vault probe / connect

    /// Probe the link for a pre-existing vault. Called before the binary
    /// "Create / Unlock" decision so we can surface a third "Connect to
    /// remote vault" branch when the other side already has one (a phone
    /// pairing with a Mac that holds the vault). Non-destructive.
    ///
    /// Waits up to ~6s for the link — on a fresh launch the connection is
    /// still coming up when the vault screen first appears, and a single
    /// failed `getSalt()` would permanently land the user on Create Vault.
    public func probeRemoteVault() async -> RemoteVaultProbe {
        guard let sync else { return .unreachable }
        var lastResult: VaultSaltResult?
        for attempt in 0..<12 {
            do {
                lastResult = try await sync.getSalt()
                break
            } catch {
                if attempt == 11 { return .unreachable }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        guard let result = lastResult else { return .unreachable }
        let trimmed = result.salt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return result.macVaultPending == true ? .macVaultLocked : .remoteEmpty }
        return .remoteHasVault(saltB64: trimmed)
    }

    /// Adopt an existing remote vault: derive the local AES key from the
    /// hub's salt + the user's master password, verify by attempting to
    /// decrypt the first entry's title (if any), then create the local
    /// vault using that same salt and pull the encrypted body down.
    ///
    /// Failure rolls back: any partial vault file written before the error
    /// is removed so the user can retry with a different password without
    /// hitting `vaultAlreadyExists`.
    public func connectToRemoteVault(password: String) async throws {
        guard let sync else {
            throw PasswordManagerError.connectFailed("Not connected to the Mac")
        }

        // Re-probe so we don't race a `salt_updated` event between view
        // appearance and submit.
        let saltResult: VaultSaltResult
        do {
            saltResult = try await sync.getSalt()
        } catch {
            throw PasswordManagerError.connectFailed("Not connected to the Mac: \(error.localizedDescription)")
        }
        let saltB64 = saltResult.salt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saltB64.isEmpty else {
            throw PasswordManagerError.connectFailed("The Mac has no vault yet — create a new vault instead.")
        }
        guard let saltData = Data(base64Encoded: saltB64) else {
            throw PasswordManagerError.connectFailed("The vault salt is not valid base64.")
        }

        // Pull the encrypted entry list before touching local disk so the
        // password-verification step can fail before we've created the
        // vault file.
        let listResult: VaultListResult
        do {
            listResult = try await sync.vaultList(sinceRev: nil)
        } catch {
            throw PasswordManagerError.connectFailed("Could not fetch remote entries: \(error.localizedDescription)")
        }

        // The vault's key: a generation-2 hub publishes it wrapped
        // (`keyring`, opened with the password and the hub's Argon2
        // parameters); a generation-1 hub's key is the Argon2 output at the
        // generation-1 defaults, which every device shares.
        let hubKeyring = saltResult.keyring
        let derivedKey: VaultKeys
        do {
            derivedKey = try await Task.detached(priority: .userInitiated) {
                if let hubKeyring {
                    var opened = try VaultKeyring.open(hubKeyring, salt: saltData, password: password)
                    opened.kek.resetBytes(in: 0..<opened.kek.count)
                    return VaultKeys(current: opened.vaultKey, generation: .gcm)
                }
                return VaultKeys.cbc(try VaultCrypto.deriveKey(
                    password: password, parameters: VaultCrypto.KDFParameters(salt: saltData)))
            }.value
        } catch VaultError.wrongPassword {
            throw PasswordManagerError.connectFailed("Wrong master password.")
        }

        // Verify the password against the first decryptable entry. With
        // zero entries we have to accept on faith — the user gets a
        // working empty vault sealed with their password and the
        // server's salt; if they got the password wrong they will simply
        // re-create it. Documented trade-off.
        // A generation-2 hub already checked it: its wrapped key opened.
        let liveEntries = listResult.entries.filter { ($0.deletedAt ?? "").isEmpty }
        if hubKeyring == nil, let probe = liveEntries.first {
            guard VaultEntryCodec.decryptFromServer(probe, key: derivedKey) != nil else {
                throw VaultError.wrongPassword
            }
        }

        // Create the local vault with the hub's salt so subsequent
        // unlocks (after quit/relaunch) derive the same key from this
        // password — the regular `unlock(password:)` path doesn't change.
        do {
            try await database.create(password: password, salt: saltData, keyring: hubKeyring)
        } catch let error as VaultError {
            throw PasswordManagerError.connectFailed(error.localizedDescription)
        } catch {
            throw PasswordManagerError.connectFailed(error.localizedDescription)
        }

        // Persist every live entry (and its custom fields) plus mirror
        // server-side soft-deletes locally. Surface the first save failure
        // loudly: if anything trips, we want to see WHY in the log rather
        // than show a quiet 0-entry list.
        // Connect-to-remote runs against a freshly-created local DB: every
        // row is new to us, so the writes are unconditional; we still stamp
        // `entry.rev = wire.rev` so future pulls have a real local rev to
        // gate against, and `header.lastSeenRev` after the loop.
        var hydrated = false
        var saveOK = 0
        var decryptFail = 0
        var saveFail = 0
        var firstSaveError: Error?
        for wire in listResult.entries {
            if !(wire.deletedAt ?? "").isEmpty {
                guard let decoded = VaultEntryCodec.decryptFromServer(wire, key: derivedKey) else {
                    decryptFail += 1
                    continue
                }
                decoded.entry.softDelete()
                decoded.entry.rev = wire.rev
                // Adopted from the server — explicitly NOT a local
                // mutation, so pending_push stays at its default
                // false. Routing through `.serverMerge` keeps the
                // local-edit chokepoint from flipping it back to 1.
                decoded.entry.pendingPush = false
                do {
                    try database.saveEntry(decoded.entry, origin: .serverMerge)
                    saveOK += 1
                } catch {
                    saveFail += 1
                    if firstSaveError == nil { firstSaveError = error }
                }
                continue
            }
            guard let decoded = VaultEntryCodec.decryptFromServer(wire, key: derivedKey) else {
                decryptFail += 1
                continue
            }
            decoded.entry.rev = wire.rev
            decoded.entry.pendingPush = false
            do {
                try database.saveEntry(decoded.entry, origin: .serverMerge)
                saveOK += 1
            } catch {
                saveFail += 1
                if firstSaveError == nil { firstSaveError = error }
            }
            try? database.deleteCustomFieldsForEntry(decoded.entry.id)
            for f in decoded.fields {
                try? database.saveCustomField(f)
            }
            hydrated = true
        }
        Log.info("connectToRemoteVault: hydrated wire=\(listResult.entries.count) saveOK=\(saveOK) decryptFail=\(decryptFail) saveFail=\(saveFail)")
        if let err = firstSaveError {
            Log.info("connectToRemoteVault: first saveEntry error: \(err)")
        }
        // Stamp lastSeenRev so the next pull starts from the high-water mark.
        try? database.updateHeaderLastSeenRev(listResult.rev)

        self.isUnlocked = true
        self.errorMessage = nil
        self.requirePasswordNextUnlock = false
        self.remoteProbe = nil
        self.forceLocalCreate = false

        do {
            try loadData()
        } catch {
            // Local hydrate failed even though the SQLite writes
            // succeeded — surface the error but keep the vault open so
            // the user can retry from the now-populated DB.
            self.errorMessage = error.localizedDescription
        }

        // Match `unlock(...)`: offer Touch ID if available and not yet
        // enabled. We treat this as a unlock for ergonomics.
        if isBiometricsAvailable && !isBiometricsEnabled {
            self.pendingPasswordForTouchID = password
            self.showTouchIDPrompt = true
        }

        // No additional pull — we just hydrated from the server. Suppress
        // the warning if `hydrated` is unused in some build configs.
        _ = hydrated
    }

    /// User chose "Create new vault instead" on the connect-remote screen.
    /// Flips the sidebar branch back to the create flow without re-probing.
    public func forceCreateNewVaultLocally() {
        self.forceLocalCreate = true
    }

    /// Re-allow the connect-remote branch after a `forceCreateNewVaultLocally`
    /// (e.g. user backed out of the create form). Currently unused but kept
    /// symmetric with the force-create call site so a future "Back" button
    /// has a single place to wire up.
    public func resetRemoteProbe() {
        self.forceLocalCreate = false
        self.remoteProbe = nil
    }

    /// Push a local entry to the hub, then on success clear the row's
    /// `pending_push` marker and stamp its `rev` to the hub-assigned value. A failed push leaves `pending_push = 1`
    /// intact so the next mutation / pull / reconnect retry covers the
    /// row. The whole flow runs in a detached Task so the UI doesn't
    /// wait on the network.
    private func replicateUpsert(_ entry: PasswordEntry) {
        guard let sync, let key = database.encryptionKey else { return }
        let fields = (try? database.fetchCustomFields(forEntry: entry.id)) ?? []
        let wire = VaultEntryCodec.encryptForUpload(entry, fields: fields, key: key)
        let entryID = entry.id
        Task { [weak self] in
            do {
                let result = try await sync.vaultUpsert(wire)
                await self?.handlePushSuccess(id: result.id ?? entryID, rev: result.rev)
            } catch {
                // Leave pending_push = 1 so the next push attempt
                // retries. Surface as a log line so a perpetually
                // failing push is visible in diagnostics.
                Log.info("replicateUpsert(\(entryID)): push failed, leaving pending_push=1: \(error)")
            }
        }
    }

    private func replicateDelete(id: String) {
        guard let sync else { return }
        Task { [weak self] in
            do {
                let result = try await sync.vaultDelete(id: id)
                await self?.handlePushSuccess(id: result.id ?? id, rev: result.rev)
            } catch {
                Log.info("replicateDelete(\(id)): push failed, leaving pending_push=1: \(error)")
            }
        }
    }

    /// Apply a successful push response: clear the row's pending-push
    /// marker, stamp its rev to the server-assigned value, and refresh
    /// the in-memory entry list so the UI's view of `rev` /
    /// `pendingPush` matches disk.
    ///
    /// Defensive: a `serverRev` less than the local row's `rev` cannot
    /// happen given the hub's atomic rev bump, but if it ever does we still
    /// treat the push as successful (the row is durably in the hub — we
    /// just got an unexpected rev value back). Logged so a regression is
    /// loud.
    private func handlePushSuccess(id: String, rev serverRev: Int64) async {
        guard isUnlocked else { return }
        if let local = vaultItems.first(where: { $0.id == id }), local.rev > serverRev {
            Log.info("handlePushSuccess(\(id)): defensive — serverRev=\(serverRev) < localRev=\(local.rev); treating as success")
        }
        do {
            try database.markPushed(id: id, rev: serverRev)
            try loadData()
        } catch {
            Log.info("handlePushSuccess(\(id)): markPushed failed: \(error)")
        }
    }

    // MARK: - Import

    @discardableResult
    public func importCSV(from url: URL) async throws -> Int {
        let count = try CSVImporter.importCSV(from: url, to: database)
        try loadData()
        return count
    }
}

// MARK: - Errors

public enum PasswordManagerError: LocalizedError, Equatable {
    case createFailed(String)
    case unlockFailed(String)
    case saveFailed(String)
    case connectFailed(String)
    /// Surface for `VaultError.headerTamperedError`. Distinct from
    /// `unlockFailed` so the UI can render the fixed PRD-21 message
    /// without a retry affordance — a tampered header is not something
    /// the user can fix by typing the password again.
    case headerTampered

    public var errorDescription: String? {
        switch self {
        case .createFailed(let reason):
            return "Failed to create vault: \(reason)"
        case .unlockFailed(let reason):
            return "Failed to unlock vault: \(reason)"
        case .saveFailed(let reason):
            return "Failed to save: \(reason)"
        case .connectFailed(let reason):
            return "Failed to connect to remote vault: \(reason)"
        case .headerTampered:
            return "Vault file appears to have been modified outside of Orchestrator \u{2014} restore from backup or contact support."
        }
    }
}

/// Result of the link probe done before deciding which UI to show in the
/// "no local vault" state.
public enum RemoteVaultProbe: Equatable {
    /// The hub has a salt on file → an existing vault we can adopt.
    case remoteHasVault(saltB64: String)
    /// The hub is reachable but has no salt yet.
    case remoteEmpty
    /// Not paired / not reachable — the UI must not silently create a
    /// vault (it would fork the salt).
    case unreachable
    /// The Mac has a vault but hasn't shared it yet (locked since the phone
    /// link started): unlock it on the Mac, never create one here.
    case macVaultLocked
}
