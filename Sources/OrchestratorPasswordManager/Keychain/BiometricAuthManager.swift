import Foundation
import LocalAuthentication
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// Thread-safe manager for biometric (Touch ID) authentication
final class BiometricAuthManager {
    static let shared = BiometricAuthManager()

    private init() {}

    // MARK: - Availability

    /// Check if biometric hardware (Face ID/Touch ID) is available on this device
    var isAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)

        if let error = error {
            Log.info("\(biometryTypeName) availability check failed: \(error.localizedDescription)")
        }

        return available
    }

    /// Returns the name of the biometry type available on this device
    var biometryTypeName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return "Biometrics"
        @unknown default:
            return "Biometrics"
        }
    }

    /// Check if biometric credentials are stored and enabled
    var isEnabled: Bool {
        // Check both UserDefaults flag and actual keychain presence
        let prefEnabled = UserDefaults.standard.bool(forKey: "touchIDEnabled")
        let hasCredentials = KeychainManager.hasMasterPassword()
        return prefEnabled && hasCredentials
    }

    // MARK: - Authentication

    /// Authenticate with Touch ID and retrieve the stored master password
    /// - Returns: The master password if authentication succeeds
    /// - Throws: BiometricError if authentication fails
    func authenticate() async throws -> String {
        guard isAvailable else {
            throw BiometricError.notAvailable
        }

        guard isEnabled else {
            throw BiometricError.notEnabled
        }

        // Step 1: Authenticate with Touch ID using LAContext
        let context = LAContext()
        context.localizedCancelTitle = "Use Password"

        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "Unlock your password vault"
            )

            guard success else {
                throw BiometricError.authenticationFailed
            }

            Log.info("Touch ID authentication successful")

            // Step 2: Retrieve password from keychain (now unlocked)
            let password = try KeychainManager.loadMasterPassword()
            return password

        } catch let error as LAError {
            Log.info("Touch ID error: \(error.code.rawValue)")
            switch error.code {
            case .userCancel:
                throw BiometricError.userCancel
            case .userFallback:
                throw BiometricError.userFallback
            case .authenticationFailed:
                throw BiometricError.authenticationFailed
            case .biometryLockout:
                throw BiometricError.biometryLockout
            case .biometryNotAvailable:
                throw BiometricError.notAvailable
            case .biometryNotEnrolled:
                throw BiometricError.notAvailable
            default:
                throw BiometricError.authenticationFailed
            }
        } catch let error as BiometricError {
            throw error
        } catch {
            throw BiometricError.keychainError(error.localizedDescription)
        }
    }

    // MARK: - Enable/Disable

    /// Enable Touch ID by storing the master password with biometric protection
    /// - Parameter password: The master password to store
    func enable(password: String) throws {
        guard isAvailable else {
            throw BiometricError.notAvailable
        }

        do {
            try KeychainManager.saveMasterPassword(password)
            UserDefaults.standard.set(true, forKey: "touchIDEnabled")
            Log.info("Touch ID enabled successfully")
        } catch {
            throw BiometricError.keychainError(error.localizedDescription)
        }
    }

    /// Disable Touch ID by removing stored credentials
    func disable() {
        KeychainManager.deleteMasterPassword()
        UserDefaults.standard.set(false, forKey: "touchIDEnabled")
        Log.info("Touch ID disabled")
    }
}

// MARK: - Errors

public enum BiometricError: LocalizedError {
    case notAvailable
    case notEnabled
    case userCancel
    case userFallback
    case authenticationFailed
    case biometryLockout
    case configurationChanged
    case keychainError(String)

    private var biometryName: String {
        BiometricAuthManager.shared.biometryTypeName
    }

    public var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "\(biometryName) is not available on this device"
        case .notEnabled:
            return "\(biometryName) is not enabled for this vault"
        case .userCancel:
            return "Authentication was cancelled"
        case .userFallback:
            return "Password entry requested"
        case .authenticationFailed:
            return "\(biometryName) authentication failed"
        case .biometryLockout:
            return "\(biometryName) is locked. Please try again later or use your password."
        case .configurationChanged:
            return "\(biometryName) configuration has changed. Please re-enter your password to re-enable \(biometryName)."
        case .keychainError(let message):
            return "Keychain error: \(message)"
        }
    }

    /// Whether the error should silently fall back to password entry
    public var shouldSilentlyFallback: Bool {
        switch self {
        case .userCancel, .userFallback:
            return true
        default:
            return false
        }
    }

    /// Whether the error indicates biometrics need to be re-enabled
    public var needsReenablement: Bool {
        switch self {
        case .configurationChanged:
            return true
        default:
            return false
        }
    }
}
