import XCTest
import OrchestratorCore
import SQLite3
@testable import OrchestratorPasswordManager

/// Tests for the pending-push marker lifecycle (PRD_20 TASK_3).
///
/// Two layers:
///   1. Apply-level pending-push short-circuit — pure-ish via the
///      `PullMerge.Sink` fake. No SQLite, no link.
///   2. SQLite-level "set on save / set on delete / clear on markPushed"
///      against a real `VaultDatabase` rooted at a per-test temp dir
///      (testVaultDirectoryOverride). The push-clear path is exercised
///      directly via `markPushed(id:rev:)` — the function the VM's
///      `handlePushSuccess` calls on a successful hub response — so
///      we don't have to stand up a sync channel.
final class PendingPushLifecycleTests: XCTestCase {
    // MARK: - Apply-level: honour pending_push on pull

    /// AC: local row has pending_push=1, pull returns a higher-rev server
    /// entry for the same id → row is skipped entirely. No decrypt, no
    /// write, no rev stamp. The in-flight local edit survives the pull.
    func testApplyHonoursPendingPushAndDoesNotClobberLocalEdit() throws {
        let wire = makeWire(id: "a", rev: 99, deletedAt: nil)
        let result = VaultListResult(entries: [wire], rev: 99)

        var decryptCalls = 0
        var writes = 0
        var tombstones = 0
        let sink = PullMerge.Sink(
            // Local row "a" has an in-flight push — must be protected.
            isPendingPush: { id in id == "a" },
            // Local rev is 10. Server rev 99 would normally outrank,
            // but the pending-push short-circuit fires first.
            localRev: { _ in 10 },
            decrypt: { _ in decryptCalls += 1; return nil },
            writeLive: { _, _, _ in writes += 1 },
            applyTombstone: { _, _ in tombstones += 1 }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(decryptCalls, 0, "pending-push row must not be decrypted")
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(tombstones, 0)
        XCTAssertEqual(stats.pendingPushSkipped, 1)
        XCTAssertEqual(stats.skipped, 0, "not a rev-gate skip — distinguishable")
    }

    /// AC: pull merge for a non-pending row still works alongside a
    /// pending-push row in the same fixture. Only the pending=0 row is
    /// touched; the pending=1 row is left alone.
    func testApplyMixedPendingAndNonPendingOnlyTouchesNonPending() throws {
        let entries = [
            makeWire(id: "pending", rev: 100, deletedAt: nil),
            makeWire(id: "clean", rev: 100, deletedAt: nil),
        ]
        let result = VaultListResult(entries: entries, rev: 100)

        var decryptedIDs: [String] = []
        var writtenIDs: [String] = []
        let sink = PullMerge.Sink(
            isPendingPush: { id in id == "pending" },
            localRev: { _ in 0 },
            decrypt: { wire in
                decryptedIDs.append(wire.id)
                return (entry: PasswordEntry(id: wire.id), fields: [])
            },
            writeLive: { entry, _, _ in writtenIDs.append(entry.id) },
            applyTombstone: { _, _ in XCTFail("no tombstones in this fixture") }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(decryptedIDs, ["clean"], "pending row must NOT be decrypted")
        XCTAssertEqual(writtenIDs, ["clean"])
        XCTAssertEqual(stats.written, 1)
        XCTAssertEqual(stats.pendingPushSkipped, 1)
    }

    /// Advisory coverage: pending-push must short-circuit even when the
    /// server-side payload would normally be applied as a tombstone.
    /// Pairs with `testApplyPendingPushBeatsTombstoneSupplant` (which
    /// covers "local pending + server live") — this one covers
    /// "local pending + server tombstone". The pending-push marker is
    /// the only override of the tombstone-apply rule.
    func testApplyPendingPushShortCircuitsServerTombstone() throws {
        let entries = [
            // pending row gets a server tombstone — must NOT be applied
            makeWire(id: "pending", rev: 50, deletedAt: "2026-05-19T10:00:00Z"),
            // clean row gets a server tombstone — must be applied
            makeWire(id: "clean", rev: 60, deletedAt: "2026-05-19T10:00:00Z"),
        ]
        let result = VaultListResult(entries: entries, rev: 60)

        var tombstoned: [(id: String, rev: Int64)] = []
        let sink = PullMerge.Sink(
            isPendingPush: { id in id == "pending" },
            localRev: { _ in 1 },
            decrypt: { _ in XCTFail("tombstone path must not decrypt"); return nil },
            writeLive: { _, _, _ in XCTFail("no live writes in this fixture") },
            applyTombstone: { id, rev in tombstoned.append((id: id, rev: rev)) }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(tombstoned.count, 1, "only the non-pending row's tombstone is applied")
        XCTAssertEqual(tombstoned.first?.id, "clean")
        XCTAssertEqual(tombstoned.first?.rev, 60)
        XCTAssertEqual(stats.tombstoned, 1)
        XCTAssertEqual(stats.pendingPushSkipped, 1)
    }

    /// Advisory coverage: a pending-push row whose server entry would
    /// ALSO have failed the rev gate must be counted under
    /// `pendingPushSkipped`, NOT `skipped`. Pins down the distinction so
    /// a future refactor that conflates the two counters fails this test.
    func testApplyPendingPushOutranksRevGateInStatsBucketing() throws {
        // Server rev (3) is below local rev (10) — would normally hit
        // the .skip arm of decide. But pending-push fires first.
        let wire = makeWire(id: "pending", rev: 3, deletedAt: nil)
        let result = VaultListResult(entries: [wire], rev: 3)

        let sink = PullMerge.Sink(
            isPendingPush: { _ in true },
            localRev: { _ in 10 },
            decrypt: { _ in XCTFail("must not decrypt"); return nil },
            writeLive: { _, _, _ in XCTFail("must not write") },
            applyTombstone: { _, _ in XCTFail("must not tombstone") }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)
        XCTAssertEqual(stats.pendingPushSkipped, 1)
        XCTAssertEqual(stats.skipped, 0, "pending short-circuit must not leak into the rev-gate skip counter")
    }

    // MARK: - VaultDatabase-level: set on save, set on delete, clear on markPushed

    /// AC: local saveEntry stamps pending_push=1 on the row.
    func testSaveEntryWithLocalEditOriginStampsPendingPush() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let entry = PasswordEntry(id: "row-1", title: "hello")
        XCTAssertFalse(entry.pendingPush, "fresh entry defaults to false")

        try db.saveEntry(entry) // default origin = .localEdit

        let reloaded = try XCTUnwrap(try db.fetchEntries().first { $0.id == "row-1" })
        XCTAssertTrue(reloaded.pendingPush, "local save must stamp pending_push=1 on disk")
        // saveEntry also mutates the in-memory entry, by design — the VM
        // relies on this so the next loadData isn't required to see the flag.
        XCTAssertTrue(entry.pendingPush)
    }

    /// AC: deleteEntry stamps pending_push=1 (because it goes through
    /// saveEntry on the soft-delete branch).
    func testDeleteEntryStampsPendingPush() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        // Seed: insert with pending_push=0 via serverMerge origin so the
        // assertion below isn't a no-op.
        let entry = PasswordEntry(id: "row-2", title: "to delete")
        try db.saveEntry(entry, origin: .serverMerge)
        let preDelete = try XCTUnwrap(try db.fetchEntries().first { $0.id == "row-2" })
        XCTAssertFalse(preDelete.pendingPush, "serverMerge save must NOT stamp pending_push")

        try db.deleteEntry(entry)

        // deleteEntry hard-deletes nothing — it soft-deletes via saveEntry
        // (deletedAt != nil), and fetchEntries filters those out. Query
        // INCLUDING tombstones to see the row.
        let tombstoned = try fetchEntryIncludingDeleted(db: db, id: "row-2")
        XCTAssertNotNil(tombstoned, "soft-delete keeps the row")
        XCTAssertTrue(tombstoned?.pendingPush ?? false, "soft-delete must stamp pending_push=1")
    }

    /// AC: serverMerge origin does NOT stamp pending_push — load-bearing
    /// for the pull writeback path (otherwise every successful pull
    /// would self-induce a push storm).
    func testSaveEntryWithServerMergeOriginDoesNotStampPendingPush() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let entry = PasswordEntry(id: "row-3", title: "from server")
        entry.pendingPush = false
        entry.rev = 42

        try db.saveEntry(entry, origin: .serverMerge)

        let reloaded = try XCTUnwrap(try db.fetchEntries().first { $0.id == "row-3" })
        XCTAssertFalse(reloaded.pendingPush)
        XCTAssertEqual(reloaded.rev, 42)
    }

    /// AC: successful push → pending_push cleared, local.rev stamped to
    /// server.rev. Direct test of the chokepoint the VM's
    /// `handlePushSuccess` calls.
    func testMarkPushedClearsPendingPushAndStampsRev() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        // Seed: row with pending_push=1, rev=0.
        let entry = PasswordEntry(id: "row-4", title: "pushed")
        try db.saveEntry(entry) // .localEdit → pending_push=1

        try db.markPushed(id: "row-4", rev: 7)

        let reloaded = try XCTUnwrap(try db.fetchEntries().first { $0.id == "row-4" })
        XCTAssertFalse(reloaded.pendingPush)
        XCTAssertEqual(reloaded.rev, 7)
    }

    /// AC: a failed push leaves pending_push=1 intact. We can't simulate
    /// a real push failure here, but the invariant under test is "if
    /// markPushed is NOT called, pending_push stays 1." That's purely
    /// structural — markPushed is the only chokepoint that clears the
    /// flag, and the VM's catch path explicitly does not call it. This
    /// test pins down that markPushed is the ONLY way out of pending=1.
    func testWithoutMarkPushedPendingPushPersistsAcrossSavesOfSameRow() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        let entry = PasswordEntry(id: "row-5", title: "stays pending")
        try db.saveEntry(entry) // pending_push=1
        XCTAssertTrue(try XCTUnwrap(db.fetchEntries().first { $0.id == "row-5" }).pendingPush)

        // No markPushed call — simulating a push that threw. Subsequent
        // local edits (re-save with new title) re-stamp pending_push=1,
        // never clearing.
        entry.title = "edited again"
        try db.saveEntry(entry)
        XCTAssertTrue(try XCTUnwrap(db.fetchEntries().first { $0.id == "row-5" }).pendingPush)
    }

    /// AC: markPushed on an absent id leaves the database state
    /// observably unchanged — no row materialised, no unrelated row
    /// touched. Defensive against the hard-delete-during-push race.
    /// A bare XCTAssertNoThrow would pass even if markPushed silently
    /// inserted a new row or clobbered an unrelated one; the assertion
    /// here is on the observable state, not the absence of a throw.
    func testMarkPushedOnAbsentRowDoesNotTouchDatabaseState() async throws {
        let db = try await openTempVault()
        defer { db.close() }

        // Seed an unrelated row so we can assert markPushed doesn't reach it.
        let alice = PasswordEntry(id: "alice", title: "alice's row")
        try db.saveEntry(alice) // .localEdit → pending_push=1
        // Stamp alice's rev to a known non-zero value via the push
        // chokepoint so we have a clear baseline (pending_push=0, rev=3).
        try db.markPushed(id: "alice", rev: 3)
        let baseline = try XCTUnwrap(try db.fetchEntries().first { $0.id == "alice" })
        XCTAssertFalse(baseline.pendingPush)
        XCTAssertEqual(baseline.rev, 3)

        // Target an id that does not exist with a wildly different rev
        // value than alice's — any leakage would be obvious.
        try db.markPushed(id: "never-existed", rev: 99)

        let after = try db.fetchEntries()
        XCTAssertEqual(after.count, 1, "no row materialised for the absent id")
        let aliceAfter = try XCTUnwrap(after.first { $0.id == "alice" })
        XCTAssertEqual(aliceAfter.rev, 3, "unrelated row's rev untouched")
        XCTAssertFalse(aliceAfter.pendingPush, "unrelated row's pending_push untouched")
    }

    // MARK: - Helpers

    /// Stand up a real `VaultDatabase` in a per-test temp directory and
    /// unlock it with a deterministic password. The vault override is
    /// reset in tearDown so other tests aren't poisoned.
    private func openTempVault() async throws -> VaultDatabase {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        VaultDatabase.testVaultDirectoryOverride = tempDir

        let db = VaultDatabase()
        try await db.create(password: "test-password-1234567890")
        return db
    }

    override func tearDown() {
        // Don't leak the test override into other test classes that share
        // the process; nil it out regardless of whether the test passed.
        if let dir = VaultDatabase.testVaultDirectoryOverride {
            try? FileManager.default.removeItem(at: dir)
        }
        VaultDatabase.testVaultDirectoryOverride = nil
        super.tearDown()
    }

    /// Query an entry including soft-deleted rows. fetchEntries filters
    /// `deleted_at IS NULL` so we need direct SQL for the tombstone test.
    private func fetchEntryIncludingDeleted(db: VaultDatabase, id: String) throws -> PasswordEntry? {
        // Indirect: re-save with deletedAt then re-fetch from the db's
        // public surface. The simplest way to introspect a tombstoned row
        // without leaking SQL out of VaultDatabase: hard-restore the row
        // (clear deletedAt), fetch it, then put deletedAt back. But that
        // mutates state. Instead, route through the public fetchEntries
        // by clearing deletedAt momentarily — no, that's worse.
        //
        // Pragmatic approach: read via the DB's existing extractor by
        // selecting all rows including deleted ones. We open a second
        // sqlite handle to the same file in read-only mode.
        let url = VaultDatabase.testVaultDirectoryOverride!
            .appendingPathComponent("vault.sqlite")
        return try SQLiteRowProbe.fetchEntryIncludingDeleted(at: url, id: id)
    }

    private func makeWire(id: String, rev: Int64, deletedAt: String?) -> EncryptedVaultEntry {
        EncryptedVaultEntry(
            id: id,
            groupID: nil,
            titleEncrypted: "title-cipher-\(id)",
            usernameEncrypted: nil,
            urlEncrypted: nil,
            passwordEncrypted: "pwd-cipher-\(id)",
            notesEncrypted: nil,
            totpSecretEncrypted: nil,
            totpPeriod: nil,
            totpDigits: nil,
            customFieldsJSONEncrypted: nil,
            rev: rev,
            createdAt: "2026-05-19T10:00:00Z",
            updatedAt: "2026-05-19T10:00:00Z",
            deletedAt: deletedAt
        )
    }
}

/// Minimal read-only probe so the tombstone-pending-push assertion can
/// see a soft-deleted row. Lives in tests; production code never needs
/// to read tombstoned rows in this shape (fetchEntries filters them).
enum SQLiteRowProbe {
    static func fetchEntryIncludingDeleted(at url: URL, id: String) throws -> PasswordEntry? {
        var dbPointer: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &dbPointer, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db = dbPointer else { return nil }
        defer { sqlite3_close(db) }

        let sql = "SELECT id, title, created_at, modified_at, deleted_at, favorite, last_used_at, tags_json, shared_with_orchestrator, rev, pending_push FROM entries WHERE id = ? LIMIT 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, id, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let entryID = String(cString: sqlite3_column_text(statement, 0))
        let title = String(cString: sqlite3_column_text(statement, 1))
        let formatter = ISO8601DateFormatter()
        let createdAt = formatter.date(from: String(cString: sqlite3_column_text(statement, 2))) ?? Date()
        let modifiedAt = formatter.date(from: String(cString: sqlite3_column_text(statement, 3))) ?? createdAt
        var deletedAt: Date? = nil
        if sqlite3_column_type(statement, 4) == SQLITE_TEXT, let text = sqlite3_column_text(statement, 4) {
            deletedAt = formatter.date(from: String(cString: text))
        }
        let rev = sqlite3_column_int64(statement, 9)
        let pending = sqlite3_column_int(statement, 10) != 0

        return PasswordEntry(
            id: entryID,
            title: title,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            deletedAt: deletedAt,
            rev: rev,
            pendingPush: pending
        )
    }
}
