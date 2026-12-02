import Foundation

/// Errors that can occur in vault operations
public enum VaultError: LocalizedError {
    case noVaultExists
    case vaultAlreadyExists
    case wrongPassword
    case corruptedData(String)
    case headerParseError(String)
    case databaseError(String)
    case cryptoError(String)
    case syncError(String)
    case etagMismatch  // Remote changed during sync, retry needed
    case keychainError(String)
    case migrationError(String)
    /// The vault header's HMAC did not verify — the file has been modified
    /// outside Orchestrator. Distinct from `headerParseError` (malformed
    /// JSON) and `wrongPassword` (token didn't decrypt). PRD_21 US-1/US-2:
    /// the user must see the exact message below with no retry affordance.
    case headerTamperedError

    public var errorDescription: String? {
        switch self {
        case .noVaultExists:
            return "No vault exists. Create a new vault first."
        case .vaultAlreadyExists:
            return "A vault already exists at this location."
        case .wrongPassword:
            return "Incorrect master password."
        case .corruptedData(let reason):
            return "Vault data is corrupted: \(reason)"
        case .headerParseError(let reason):
            return "Failed to parse vault header: \(reason)"
        case .databaseError(let reason):
            return "Database error: \(reason)"
        case .cryptoError(let reason):
            return "Cryptographic error: \(reason)"
        case .syncError(let reason):
            return "Sync error: \(reason)"
        case .etagMismatch:
            return "Remote vault changed during sync, retrying..."
        case .keychainError(let reason):
            return "Keychain error: \(reason)"
        case .migrationError(let reason):
            return "Migration error: \(reason)"
        case .headerTamperedError:
            return "Vault file appears to have been modified outside of Orchestrator \u{2014} restore from backup or contact support."
        }
    }
}
