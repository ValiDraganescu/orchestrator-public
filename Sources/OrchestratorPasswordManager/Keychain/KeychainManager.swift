import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif
import Security

/// Manages secure storage of credentials in macOS Keychain
struct KeychainManager {
    /// Service identifier for keychain items
    private static let service = "com.valentineos.vault"

    /// Account identifiers for different credentials
    private enum Account: String {
        case masterPassword = "vault.masterPassword"
    }

    // MARK: - Biometric Master Password

    // NOTE: We use regular keychain storage (not biometric-protected) because
    // biometric access control flags require the app to be signed with a valid
    // Apple Developer certificate. Instead, we authenticate with Touch ID
    // separately using LAContext before accessing the keychain.

    /// Save master password to keychain (standard protection, no biometric flag)
    /// Touch ID authentication is handled separately by BiometricAuthManager.
    ///
    /// Upsert semantics: we first try `SecItemAdd`; on `errSecDuplicateItem`
    /// (-25299) we fall back to `SecItemUpdate`. The earlier delete-then-add
    /// approach failed when a pre-existing item was synchronizable (iCloud
    /// keychain) or had a different accessibility class, because the
    /// narrowly-keyed delete didn't match it but the add then collided.
    static func saveMasterPassword(_ password: String) throws {
        let data = Data(password.utf8)

        // Best-effort sweep of any prior copy across synchronizable/non-
        // synchronizable variants so the add path is clean. Status is
        // ignored — errSecItemNotFound is the happy case.
        let sweepQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Account.masterPassword.rawValue,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        SecItemDelete(sweepQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Account.masterPassword.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess { return }

        if addStatus == errSecDuplicateItem {
            // Race or stubborn iCloud copy: update in place.
            let lookup: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: Account.masterPassword.rawValue,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
            ]
            let attrs: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(lookup as CFDictionary, attrs as CFDictionary)
            if updateStatus == errSecSuccess { return }
            Log.info("saveMasterPassword: update fallback failed with status \(updateStatus)")
            throw VaultError.keychainError("Failed to save master password: \(updateStatus)")
        }

        Log.info("saveMasterPassword: Failed with status \(addStatus)")
        throw VaultError.keychainError("Failed to save master password: \(addStatus)")
    }

    /// Load master password from keychain
    /// Note: Touch ID authentication should be performed BEFORE calling this
    static func loadMasterPassword() throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Account.masterPassword.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let password = String(data: data, encoding: .utf8) else {
                throw VaultError.keychainError("Invalid password data in keychain")
            }
            return password

        case errSecItemNotFound:
            throw BiometricError.notEnabled

        default:
            throw VaultError.keychainError("Failed to load master password: \(status)")
        }
    }

    /// Check if master password is stored in keychain
    static func hasMasterPassword() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Account.masterPassword.rawValue
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    /// Delete master password from keychain. Sweeps both synchronizable
    /// (iCloud Keychain) and non-synchronizable copies so a stray iCloud
    /// item doesn't haunt the next enable/disable cycle.
    static func deleteMasterPassword() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Account.masterPassword.rawValue,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]

        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Generic Keychain Operations

    private static func save(value: String, for account: Account) throws {
        let data = Data(value.utf8)

        // First, try to delete existing item
        delete(for: account)

        // Create new item
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]

        let status = SecItemAdd(query as CFDictionary, nil)

        guard status == errSecSuccess else {
            throw VaultError.keychainError("Failed to save to keychain: \(status)")
        }
    }

    private static func load(for account: Account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }

        return string
    }

    private static func delete(for account: Account) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue
        ]

        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Utility

    /// Update a single credential value
    private static func updateCredential(_ account: Account, value: String) throws {
        try save(value: value, for: account)
    }
}
