import Combine
import Foundation
import OrchestratorCore
import OrchestratorPasswordManager

/// Keeps env set variables linked to Passwords entries up to date: on every
/// change to the unlocked vault's entries or to `VaultShares`, the linked
/// values are copied into the sets' Keychain items
/// (`TerminalStore.refreshVaultLinkedVars`), so terminals spawn with them
/// while the vault is locked. Started once at boot.
@MainActor
final class VaultEnvLinkSync {
    static let shared = VaultEnvLinkSync()
    private var cancellable: AnyCancellable?

    func start(store: TerminalStore, passwordVM: PasswordManagerViewModel, shares: VaultShares) {
        guard cancellable == nil else { return }
        // The first emission is boot (vault locked, nothing to copy): skip
        // it so the sets' Keychain items aren't read on main before
        // `EnvSetVault.warm` has filled the cache.
        cancellable = passwordVM.$allEntries
            .combineLatest(shares.$projectsByEntry)
            .dropFirst()
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak store, weak passwordVM, weak shares] _ in
                guard let store, let passwordVM, let shares else { return }
                Self.refresh(store: store, passwordVM: passwordVM, shares: shares)
            }
    }

    static func refresh(store: TerminalStore, passwordVM: PasswordManagerViewModel, shares: VaultShares) {
        var byID: [String: PasswordEntry] = [:]
        if passwordVM.isUnlocked {
            for entry in passwordVM.allEntries where !entry.isDeleted { byID[entry.id] = entry }
        }
        let lookup: ((String) -> VaultEntryValues?)? = passwordVM.isUnlocked
            ? { id in byID[id].map { values($0, passwordVM: passwordVM) } }
            : nil
        let changed = store.refreshVaultLinkedVars(shares: shares, lookup: lookup)
        if changed > 0 { Log.info("VaultEnvLinkSync: refreshed linked values in \(changed) env set(s)") }
    }

    /// The fields of an entry a variable can link to, decrypted now: the
    /// store asks only for entries a variable is linked to.
    @MainActor
    static func values(_ entry: PasswordEntry, passwordVM: PasswordManagerViewModel) -> VaultEntryValues {
        var custom: [String: String] = [:]
        for field in entry.customFields where !field.isDeleted && !field.key.isEmpty {
            custom[field.key] = passwordVM.reveal(field)
        }
        return VaultEntryValues(title: entry.title, username: entry.username,
                                password: passwordVM.reveal(.password, of: entry),
                                url: entry.url, custom: custom)
    }
}
