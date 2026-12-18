import CryptoKit
import Foundation

/// The one way to plaintext. Entries and custom fields hold their secret
/// fields sealed (password, TOTP secret, notes, custom field values); a
/// view, the extension fill or an env-set link asks here at the moment it
/// needs the value (eye, copy, fill, edit, a TOTP tick) and keeps the
/// result only as long as it shows it. Nothing here caches plaintext.
///
/// Limits (by design, see CONTEXT.md "Secret fields"): the Vault key stays
/// in memory while unlocked, so this shrinks how much plaintext sits in
/// memory and for how long; it is not a boundary against a process that can
/// read this app's memory. Swift strings can't be reliably zeroed.
public enum EntrySecret: Sendable {
    case password, totpSecret, notes
}

/// What the dashboard knows about a password: never the password.
struct PasswordHealth {
    let isWeak: Bool
    let fingerprint: Data?
}

extension PasswordManagerViewModel {
    /// Plaintext of a sealed value; "" when empty, locked, or unreadable.
    public func reveal(_ sealed: String?) -> String {
        guard let sealed, !sealed.isEmpty, let key = database.encryptionKey else { return "" }
        return VaultDatabase.decryptField(sealed, key: key) ?? ""
    }

    public func reveal(_ secret: EntrySecret, of entry: PasswordEntry) -> String {
        switch secret {
        case .password: return reveal(entry.passwordSealed)
        case .totpSecret: return reveal(entry.totpSecretSealed)
        case .notes: return reveal(entry.notesSealed)
        }
    }

    public func reveal(_ field: CustomField) -> String {
        reveal(field.sealedValue)
    }

    /// Seal plaintext for storage on an entry or field; nil for "" (and
    /// while locked, which callers can't reach: editing needs the vault open).
    public func seal(_ plaintext: String) -> String? {
        guard !plaintext.isEmpty, let key = database.encryptionKey else { return nil }
        return VaultDatabase.encryptField(plaintext, key: key)
    }

    /// The current TOTP code, decrypting the secret for this one computation.
    public func totpCode(for entry: PasswordEntry) -> String? {
        let secret = reveal(.totpSecret, of: entry)
        guard !secret.isEmpty else { return nil }
        return TOTPGenerator.generate(secret: secret, period: entry.totpPeriod, digits: entry.totpDigits)
    }

    // MARK: - Password health

    /// Weak / reused flags for the dashboard, computed without keeping any
    /// password: each one is decrypted, measured and fingerprinted (an HMAC
    /// under a key derived from the vault key, so equal passwords match and
    /// the fingerprint reveals nothing without the key), then dropped. The
    /// result is cached per ciphertext, so only new passwords are opened.
    func computePasswordHealth(_ entries: [PasswordEntry]) {
        guard let key = database.encryptionKey else { return }
        let fingerprintKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key.current),
            info: Data("orchestrator-password-fingerprint-v1".utf8),
            outputByteCount: 32)
        for entry in entries {
            guard let sealed = entry.passwordSealed, !sealed.isEmpty else {
                entry.passwordIsWeak = false
                entry.passwordFingerprint = nil
                continue
            }
            let health: PasswordHealth
            if let cached = passwordHealthCache[sealed] {
                health = cached
            } else if let plain = VaultDatabase.decryptField(sealed, key: key), !plain.isEmpty {
                health = PasswordHealth(
                    isWeak: plain.count < 12,
                    fingerprint: Data(HMAC<SHA256>.authenticationCode(for: Data(plain.utf8), using: fingerprintKey)))
                passwordHealthCache[sealed] = health
            } else {
                health = PasswordHealth(isWeak: false, fingerprint: nil)
            }
            entry.passwordIsWeak = health.isWeak
            entry.passwordFingerprint = health.fingerprint
        }
    }
}
