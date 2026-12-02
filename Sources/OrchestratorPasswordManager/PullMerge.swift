import Foundation
// The iOS app links this file directly into its target (no SwiftPM modules),
// so the types resolve same-target and the import must vanish there.
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// Rev-gated merge of a server `vaultList()` result into the local vault.
///
/// PRD_20 TASK_2 replaces `pullFromLink`'s unconditional clobber with a
/// per-entry decision keyed on `server.rev` vs the local row's `rev`:
///
/// 1. Tombstone (`deletedAt` non-empty) → apply soft-delete only when
///    `server.rev > local.rev`. Stamp `local.rev = server.rev`.
/// 2. Live entry → decrypt and write only when `server.rev > local.rev`.
///    Stamp `local.rev = server.rev`.
/// 3. `server.rev <= local.rev` → no-op. NOT decrypted, NOT written, NOT
///    even touched. This is the load-bearing optimisation for US-2: a
///    pull with no new server-side changes must do zero crypto + zero
///    SQLite writes.
///
/// After all entries process without throwing, `header.lastSeenRev =
/// currentRev` is persisted. A throw mid-loop leaves the header at its
/// prior value so the next pull retries from the same high-water rev.
///
/// `pending_push` is not consulted in this slice — TASK_3 layers that on
/// top. Local edits remain clobberable in this window, by design.
enum PullMerge {
    /// Decision produced by `decide(...)` for a single server entry.
    /// Pure value type so the gating logic is unit-testable without
    /// touching SQLite, the link, or the decryptor.
    enum Action: Equatable {
        /// `server.rev <= local.rev` — full no-op.
        case skip
        /// Tombstone with `server.rev > local.rev` — soft-delete locally
        /// and stamp `local.rev = serverRev`.
        case applyTombstone(serverRev: Int64)
        /// Live entry with `server.rev > local.rev` — decrypt, write,
        /// stamp `local.rev = serverRev`.
        case writeLive(serverRev: Int64)
    }

    /// Pure decision function. No side effects, no I/O.
    static func decide(server: EncryptedVaultEntry, localRev: Int64) -> Action {
        guard server.rev > localRev else { return .skip }
        let isTombstone = !(server.deletedAt ?? "").isEmpty
        return isTombstone
            ? .applyTombstone(serverRev: server.rev)
            : .writeLive(serverRev: server.rev)
    }

    /// Tally returned from `apply(...)` for caller logging / tests.
    struct Stats: Equatable {
        var skipped: Int = 0
        var written: Int = 0
        var tombstoned: Int = 0
        /// Live entries we tried to apply but whose decryption failed.
        /// Counted, not thrown — a single bad payload should not poison
        /// the whole pull, matching the prior `try? database.saveEntry`
        /// tolerance.
        var decryptFailures: Int = 0
        /// Rows skipped because the local copy was `pending_push = 1` —
        /// distinct from `skipped`, which counts rev-gated no-ops. Useful
        /// in logs to confirm an in-flight local edit was preserved.
        var pendingPushSkipped: Int = 0
    }

    /// Side-effecting orchestrator. Reads local rev from a closure, decrypts
    /// via a closure, writes through a closure-style sink. All injectable so
    /// tests can pass a counting decryptor + an in-memory sink to assert the
    /// AC: "zero decrypts when no server entry outranks local."
    ///
    /// PRD_20 TASK_3 adds a pending-push short-circuit: BEFORE the gating
    /// decision runs, we ask the sink whether the local row is currently
    /// holding an unsent local edit (`pending_push = 1`). If so, the row
    /// is skipped entirely — no decrypt, no write, no rev stamp — so the
    /// in-flight local edit survives the incoming pull and resolves via
    /// server-wins-by-rev once the local push lands. This is the only
    /// override of the tombstone-supplant rule.
    ///
    /// On success the caller is responsible for persisting
    /// `header.lastSeenRev = result.rev` — this function returns the stats
    /// and leaves header persistence to the VM so the throw-mid-loop AC is
    /// trivially correct (we never write the header on the throwing path).
    static func apply(
        result: VaultListResult,
        sink: Sink
    ) throws -> Stats {
        var stats = Stats()
        for wire in result.entries {
            if sink.isPendingPush(wire.id) {
                // In-flight local edit — leave the local row alone.
                // Does NOT consume a slot in skipped/written/tombstoned
                // so the caller can tell "skipped because rev didn't
                // outrank" apart from "skipped because pending push".
                stats.pendingPushSkipped += 1
                continue
            }
            let localRev = sink.localRev(wire.id)
            switch decide(server: wire, localRev: localRev) {
            case .skip:
                stats.skipped += 1
                continue
            case .applyTombstone(let serverRev):
                try sink.applyTombstone(wire.id, serverRev)
                stats.tombstoned += 1
            case .writeLive(let serverRev):
                guard let decoded = sink.decrypt(wire) else {
                    stats.decryptFailures += 1
                    continue
                }
                try sink.writeLive(decoded.entry, decoded.fields, serverRev)
                stats.written += 1
            }
        }
        return stats
    }

    /// Injected dependency surface. Production wires this to a real
    /// `VaultDatabase` + `VaultEntryCodec`; tests pass a fake with
    /// counters.
    struct Sink {
        /// True when the local row with `id` has an unsent local edit
        /// (`pending_push = 1`). Apply consults this BEFORE the rev
        /// gate so the local edit is preserved across the incoming
        /// pull — even against a tombstone. Return false for unknown
        /// ids (no local row → no pending push to protect).
        var isPendingPush: (_ id: String) -> Bool
        /// Current rev for the row with `id`. Return 0 for unknown ids
        /// (server is informing us of a row we've never seen).
        var localRev: (_ id: String) -> Int64
        /// Decrypt a server payload into the local in-memory shape, or
        /// nil on failure (corrupt blob, wrong key, …). Called ONLY on
        /// `.writeLive` — the AC's zero-decrypt invariant depends on
        /// this being the single decrypt entry point.
        var decrypt: (EncryptedVaultEntry) -> (entry: PasswordEntry, fields: [CustomField])?
        /// Persist a live entry + its custom-field bundle at the given
        /// rev. Production stamps `entry.rev = rev`, sets
        /// `pendingPush = false`, then calls
        /// `VaultDatabase.saveEntry(_:, origin: .serverMerge)` so the
        /// pending-push marker is NOT re-set by the local-edit
        /// chokepoint.
        var writeLive: (_ entry: PasswordEntry, _ fields: [CustomField], _ rev: Int64) throws -> Void
        /// Soft-delete the existing row (if any) with the new rev
        /// stamp. If the id is unknown locally this is a no-op record
        /// of the server's tombstone — implementations can choose to
        /// materialise a soft-deleted shell or silently ignore.
        var applyTombstone: (_ id: String, _ rev: Int64) throws -> Void
    }
}
