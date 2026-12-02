import Foundation
import OrchestratorCore
import OrchestratorPasswordManager

// MARK: - Passwords list cache

/// Per-render projection cache for the Passwords entry list.
///
/// At 800+ entries, eagerly mapping every `PasswordEntry` to a
/// `MockPasswordEntry` via `PasswordsAdapter.make` (URL parsing,
/// domain extraction, djb2 hashing) on every keystroke is the
/// dominant cost in the list. This cache keys the projection and a
/// lowercased search "haystack" by `id` and invalidates entries when
/// `modifiedAt` shifts — so a stable vault costs O(1) lookups per
/// entry on subsequent renders.
///
/// Owned by `PasswordsDetail` as a plain `@State` reference (no
/// `@Published` — invalidation is driven by the entries themselves,
/// not by re-publishing the cache). Single-threaded under the main
/// actor, so no locking.
@MainActor
final class PasswordsListCache {
    private struct Slot {
        let stamp: TimeInterval
        let mock: MockPasswordEntry
        let haystack: String
    }

    private var slots: [String: Slot] = [:]

    func projected(for entry: PasswordEntry) -> MockPasswordEntry {
        PerfLog.bump("PasswordsListCache.projected.calls")
        return ensureFresh(for: entry).mock
    }

    func searchHaystack(for entry: PasswordEntry) -> String {
        PerfLog.bump("PasswordsListCache.searchHaystack.calls")
        return ensureFresh(for: entry).haystack
    }

    /// Drop cached entries whose ids no longer appear in `live`. Keeps
    /// the dictionary from drifting upward as the vault rotates over
    /// many sessions.
    func prune(retaining live: [PasswordEntry]) {
        guard slots.count > live.count else { return }
        let keep = Set(live.map(\.id))
        slots = slots.filter { keep.contains($0.key) }
    }

    private func ensureFresh(for entry: PasswordEntry) -> Slot {
        let stamp = entry.modifiedAt.timeIntervalSince1970
        if let slot = slots[entry.id], slot.stamp == stamp {
            PerfLog.bump("PasswordsListCache.hits")
            return slot
        }
        PerfLog.bump("PasswordsListCache.misses")
        let mock = PasswordsAdapter.make(entry)
        let haystack = makeHaystack(entry: entry, mock: mock)
        let slot = Slot(stamp: stamp, mock: mock, haystack: haystack)
        slots[entry.id] = slot
        return slot
    }

    private func makeHaystack(entry: PasswordEntry, mock: MockPasswordEntry) -> String {
        var parts: [String] = []
        parts.reserveCapacity(5)
        if !mock.title.isEmpty { parts.append(mock.title) }
        if !entry.username.isEmpty { parts.append(entry.username) }
        if !mock.domain.isEmpty { parts.append(mock.domain) }
        if !entry.url.isEmpty { parts.append(entry.url) }
        return parts.joined(separator: " ").lowercased()
    }
}
