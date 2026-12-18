import Foundation
import SwiftUI
import OrchestratorPasswordManager

/// Per-screen state for the Passwords tab, **split into two
/// ObservableObjects** so that SwiftUI's environment-object dependency
/// tracking (which is at the object level, not at the @Published-field
/// level) doesn't cross-couple unrelated screens.
///
/// Why two classes? `PasswordsSidebar` reads selection but never the
/// search term. While they lived together on a single `PasswordsState`,
/// every keystroke into the search field pushed `objectWillChange`
/// through the *entire* state object — invalidating the sidebar even
/// though the sidebar's inputs hadn't changed. The result was an extra
/// `PasswordsSidebar` render per keystroke, which dragged in another
/// `PasswordsDetail` render through the shared `AppShellLayout`
/// commit and turned a 5ms filter into a perceived ~1s of lag.
///
/// Split rule:
/// * `PasswordsSelectionState` — read by **both** Sidebar and Detail.
///   The sidebar mutates this (taps), Detail mutates this (entry
///   select). A change here legitimately invalidates both.
/// * `PasswordsSearchState` — read by Detail only. A change here only
///   invalidates Detail. Sidebar holds NO reference to it.
///
/// Lifetime mirrors `AppState`: one of each per window, `@StateObject`s
/// in `OrchestratorWindow`, injected via `.environmentObject(...)`. Mutations come from user interaction —
/// never from a view body. See CLAUDE.md "Render-cycle safety".
@MainActor
final class PasswordsSelectionState: ObservableObject {
    /// Sidebar scope (All / Favorites / Recently Used / Shared / a tag).
    @Published var passwordSidebarSelection: VaultSidebarSelection = .all

    /// ID of the selected `PasswordEntry` from the real vault. The
    /// concrete type is `String` (UUID-as-string) because
    /// `PasswordEntry.id: String`; we leave the alias as the model's
    /// `ID` so a future switch to a typed UUID is local.
    @Published var selectedEntryID: PasswordEntry.ID? = nil

    /// Drives the entry-edit sheet. Hoisted on `PasswordsDetail` so
    /// `.sheet(item:)` is owned by a stable parent, not a list row
    /// (CLAUDE.md "Sheet hoisting"). `nil` keeps the sheet closed.
    @Published var entryEditTarget: EntryEditTarget? = nil

    /// Drives the CSV import sheet. Toggled by the sidebar import
    /// action; the sheet itself lives on `PasswordsDetail`.
    @Published var showCSVImport: Bool = false
    /// Passwords ▸ ⊕ ▸ Vault Encryption… (`VaultEncryptionSheet`).
    @Published var showVaultEncryption: Bool = false

    /// The attachment open in the viewer beside each entry, per entry (the
    /// place): coming back to an entry shows the file it had open. The
    /// decrypted bytes live only in the viewer; locking the vault drops it.
    @Published var viewedAttachments: [PasswordEntry.ID: PasswordAttachment.ID] = [:]

    /// Transient toast text shown over the Passwords detail (used for
    /// "Copied" feedback). Set to nil to dismiss.
    @Published var passwordToast: String? = nil
}

/// Search-only slice for the Passwords screen. Lives on its own
/// `ObservableObject` so that mutations on every keystroke do NOT
/// invalidate `PasswordsSidebar`, which doesn't read it. Only
/// `PasswordsDetail` injects this.
@MainActor
final class PasswordsSearchState: ObservableObject {
    /// Current search term. `PasswordsDetail` binds the SearchBar
    /// directly to this property — no debounce intermediate. The
    /// filter pass is sub-5ms even on 800-entry vaults (see
    /// `PasswordsListCache`), so write-through-on-keystroke is fine
    /// at 60 fps.
    @Published var passwordSearch: String = ""
}
