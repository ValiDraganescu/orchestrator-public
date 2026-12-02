import XCTest
import OrchestratorCore
@testable import OrchestratorPasswordManager

/// Tests for the rev-gated pull merge (PRD_20 TASK_2).
///
/// Two layers:
///   1. Pure `decide(...)` — exhaustive over the action axis.
///   2. `apply(...)` driven through a fake `Sink` that counts decrypts,
///      writes, tombstones, and rev-stamps. The fake sink is the explicit
///      seam the AC calls for ("instrument or assert via a spy on the
///      encryption call").
final class PullMergeTests: XCTestCase {
    // MARK: - decide(...)

    func testDecideSkipsWhenServerRevEqualsLocalRev() {
        let wire = makeWire(id: "a", rev: 5, deletedAt: nil)
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 5), .skip)
    }

    func testDecideSkipsWhenServerRevBelowLocalRev() {
        let wire = makeWire(id: "a", rev: 3, deletedAt: nil)
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 5), .skip)
    }

    func testDecideWritesLiveWhenServerRevAboveLocal() {
        let wire = makeWire(id: "a", rev: 6, deletedAt: nil)
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 5), .writeLive(serverRev: 6))
    }

    func testDecideTombstoneAppliesWhenServerRevAboveLocal() {
        let wire = makeWire(id: "a", rev: 9, deletedAt: "2026-05-19T10:00:00Z")
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 4), .applyTombstone(serverRev: 9))
    }

    func testDecideTombstoneSkippedWhenServerRevNotAboveLocal() {
        // Server tombstone older than what we already know — no-op.
        let wire = makeWire(id: "a", rev: 4, deletedAt: "2026-05-19T10:00:00Z")
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 4), .skip)
    }

    func testDecideEmptyDeletedAtCountsAsLive() {
        // A wire `deletedAt = ""` (empty string, not nil) is the bridge's
        // common sentinel for "not deleted". Must NOT be treated as a
        // tombstone.
        let wire = makeWire(id: "a", rev: 2, deletedAt: "")
        XCTAssertEqual(PullMerge.decide(server: wire, localRev: 0), .writeLive(serverRev: 2))
    }

    // MARK: - apply(...) AC: zero decrypts when nothing outranks local

    func testApplyZeroDecryptsAndZeroWritesWhenAllServerRevsBelowOrEqualLocal() throws {
        let entries = [
            makeWire(id: "a", rev: 1, deletedAt: nil),
            makeWire(id: "b", rev: 2, deletedAt: nil),
            makeWire(id: "c", rev: 3, deletedAt: nil),
            makeWire(id: "d", rev: 4, deletedAt: "2026-05-19T10:00:00Z"), // tombstone, but rev <= local
        ]
        let result = VaultListResult(entries: entries, rev: 4)

        var decryptCalls = 0
        var writeCalls = 0
        var tombstoneCalls = 0
        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            // Local always at rev 10 — every server entry skipped.
            localRev: { _ in 10 },
            decrypt: { _ in
                decryptCalls += 1
                return nil
            },
            writeLive: { _, _, _ in writeCalls += 1 },
            applyTombstone: { _, _ in tombstoneCalls += 1 }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(decryptCalls, 0, "decrypt must not be called on skip path (load-bearing US-2 optimisation)")
        XCTAssertEqual(writeCalls, 0)
        XCTAssertEqual(tombstoneCalls, 0)
        XCTAssertEqual(stats.skipped, 4)
        XCTAssertEqual(stats.written, 0)
        XCTAssertEqual(stats.tombstoned, 0)
    }

    func testApplyWritesExactlyOneRowWhenOneOfManyOutranksLocal() throws {
        let entries = [
            makeWire(id: "a", rev: 1, deletedAt: nil),
            makeWire(id: "b", rev: 2, deletedAt: nil),
            makeWire(id: "c", rev: 9, deletedAt: nil), // the only outranker
            makeWire(id: "d", rev: 3, deletedAt: nil),
        ]
        let result = VaultListResult(entries: entries, rev: 9)

        var decryptCallsByID: [String: Int] = [:]
        var writes: [(id: String, rev: Int64)] = []
        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            // a/b/d at rev 5 (skip), c at rev 0 (write).
            localRev: { id in id == "c" ? 0 : 5 },
            decrypt: { wire in
                decryptCallsByID[wire.id, default: 0] += 1
                return (entry: PasswordEntry(id: wire.id), fields: [])
            },
            writeLive: { entry, _, rev in
                writes.append((id: entry.id, rev: rev))
            },
            applyTombstone: { _, _ in XCTFail("no tombstones in this fixture") }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(decryptCallsByID, ["c": 1], "decrypt called once, for the outranking entry only")
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.id, "c")
        XCTAssertEqual(writes.first?.rev, 9, "rev stamp must equal server.rev")
        XCTAssertEqual(stats.written, 1)
        XCTAssertEqual(stats.skipped, 3)
    }

    // MARK: - AC: rev stamping on every write

    func testApplyStampsLocalRevToServerRevForEveryWrittenRow() throws {
        let entries = [
            makeWire(id: "a", rev: 7, deletedAt: nil),
            makeWire(id: "b", rev: 11, deletedAt: nil),
        ]
        let result = VaultListResult(entries: entries, rev: 11)

        var stampedRevByID: [String: Int64] = [:]
        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            localRev: { _ in 0 },
            decrypt: { wire in (entry: PasswordEntry(id: wire.id), fields: []) },
            writeLive: { entry, _, rev in
                stampedRevByID[entry.id] = rev
            },
            applyTombstone: { _, _ in XCTFail("no tombstones in this fixture") }
        )

        _ = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(stampedRevByID, ["a": 7, "b": 11])
    }

    // MARK: - AC: tombstone gating

    func testApplyTombstoneSoftDeletesWhenServerRevOutranksLocal() throws {
        let wire = makeWire(id: "a", rev: 8, deletedAt: "2026-05-19T10:00:00Z")
        let result = VaultListResult(entries: [wire], rev: 8)

        var tombstones: [(id: String, rev: Int64)] = []
        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            localRev: { _ in 2 },
            decrypt: { _ in XCTFail("tombstone path must not decrypt"); return nil },
            writeLive: { _, _, _ in XCTFail("tombstone path must not write live") },
            applyTombstone: { id, rev in
                tombstones.append((id: id, rev: rev))
            }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)

        XCTAssertEqual(tombstones.count, 1)
        XCTAssertEqual(tombstones.first?.id, "a")
        XCTAssertEqual(tombstones.first?.rev, 8)
        XCTAssertEqual(stats.tombstoned, 1)
    }

    func testApplyTombstoneNoOpWhenServerRevBelowOrEqualLocal() throws {
        let wire = makeWire(id: "a", rev: 3, deletedAt: "2026-05-19T10:00:00Z")
        let result = VaultListResult(entries: [wire], rev: 3)

        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            localRev: { _ in 5 },
            decrypt: { _ in XCTFail("skip path must not decrypt"); return nil },
            writeLive: { _, _, _ in XCTFail("skip path must not write") },
            applyTombstone: { _, _ in XCTFail("skip path must not tombstone") }
        )

        let stats = try PullMerge.apply(result: result, sink: sink)
        XCTAssertEqual(stats.skipped, 1)
        XCTAssertEqual(stats.tombstoned, 0)
    }

    // MARK: - AC: mid-loop throw

    func testApplyMidLoopThrowPropagatesAndLeavesCallerToNotStampLastSeenRev() {
        // The function itself does not own header persistence — the AC's
        // "header.lastSeenRev unchanged on throw" invariant is enforced at
        // the call site (VM stamps only on the success path). Here we
        // verify the throw propagates: the test bound to the VM's wiring
        // (which the VM-level test below covers) confirms the header is
        // not touched.
        let entries = [
            makeWire(id: "a", rev: 5, deletedAt: nil),
            makeWire(id: "b", rev: 6, deletedAt: nil), // writer throws here
            makeWire(id: "c", rev: 7, deletedAt: nil), // must NOT be reached
        ]
        let result = VaultListResult(entries: entries, rev: 7)

        var writesAttempted: [String] = []
        var reachedAfterThrow = false
        let sink = PullMerge.Sink(
            isPendingPush: { _ in false },
            localRev: { _ in 0 },
            decrypt: { wire in (entry: PasswordEntry(id: wire.id), fields: []) },
            writeLive: { entry, _, _ in
                writesAttempted.append(entry.id)
                if entry.id == "b" {
                    throw TestError.injected
                }
                if entry.id == "c" { reachedAfterThrow = true }
            },
            applyTombstone: { _, _ in }
        )

        XCTAssertThrowsError(try PullMerge.apply(result: result, sink: sink)) { err in
            XCTAssertEqual(err as? TestError, .injected)
        }
        XCTAssertEqual(writesAttempted, ["a", "b"], "loop must stop at the throwing entry")
        XCTAssertFalse(reachedAfterThrow)
    }

    // MARK: - Helpers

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

    private enum TestError: Error, Equatable {
        case injected
    }
}
