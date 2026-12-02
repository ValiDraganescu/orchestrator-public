import Foundation

/// Env set variables linked to Passwords entries: the copy kept in each
/// set's Keychain item, so spawning never needs the vault unlocked.
extension TerminalStore {
    /// Bring every linked variable's copied value up to date and return how
    /// many sets changed. `lookup` gives an entry's fields while the vault
    /// is unlocked (nil for an entry that is gone); pass nil while it is
    /// locked. An entry no longer shared with the set's project empties the
    /// copy either way; with the vault locked, every other copy is kept.
    @discardableResult
    public func refreshVaultLinkedVars(shares: VaultShares, lookup: ((String) -> VaultEntryValues?)?) -> Int {
        var changedSets = 0
        for root in roots + appHomeRoots {
            for set in root.envSets {
                let vars = EnvSetVault.vars(set.id)
                guard vars.contains(where: { $0.link != nil }) else { continue }
                let updated = vars.map { Self.refreshed($0, projectID: root.id, shares: shares, lookup: lookup) }
                guard !zip(vars, updated).allSatisfy({ $0.sameContent(as: $1) }) else { continue }
                EnvSetVault.save(set.id, name: set.name, vars: updated)
                changedSets += 1
            }
        }
        return changedSets
    }

    static func refreshed(_ v: EnvVar, projectID: UUID, shares: VaultShares,
                          lookup: ((String) -> VaultEntryValues?)?) -> EnvVar {
        guard var link = v.link else { return v }
        var out = v
        if !shares.isShared(link.entryID, with: projectID) {
            out.value = ""
        } else if let lookup {
            if let entry = lookup(link.entryID) {
                out.value = link.field.value(in: entry) ?? ""
                link.entryTitle = entry.title
                out.link = link
            } else {
                out.value = ""
            }
        }
        return out
    }
}
