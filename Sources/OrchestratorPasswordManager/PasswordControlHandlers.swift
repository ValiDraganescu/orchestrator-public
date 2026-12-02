import Foundation
import OrchestratorCore
import OrchestratorShared

/// Builds the `PasswordCommandHandlers` struct that the app's ControlServer
/// installs at boot. Lives in `OrchestratorPasswordManager` so any future
/// host can share the same factory — everything it touches
/// (`PasswordManagerViewModel`, `PasswordEntry`, `TOTPGenerator`) already
/// lives in this module.
///
/// The three commands here (password_search / password_fill / password_save)
/// are hit by the Chrome/Firefox extension via the orc native-messaging
/// host. The host is a separate process; it ships JSON over the project
/// socket and we forward to the same `passwordVM` instance the UI is bound
/// to. All three execute on @MainActor (matching the VM's actor isolation)
/// and try a biometric (Touch ID) auto-unlock when the vault is locked so
/// the extension keeps working without the user opening the app first.
/// If biometrics aren't enabled, fall back to the original
/// `vault_locked: …` error — the host surfaces that string verbatim to the
/// extension so the popup can show a "Open Orchestrator to unlock"
/// affordance.
public enum PasswordControlHandlers {
    public static func make(passwordVM: PasswordManagerViewModel) -> PasswordCommandHandlers {
        PasswordCommandHandlers(
            search: { req in try await search(req: req, passwordVM: passwordVM) },
            fill: { req in try await fill(req: req, passwordVM: passwordVM) },
            save: { req in try await save(req: req, passwordVM: passwordVM) }
        )
    }

    /// Auto-unlock the vault via Touch ID when locked and biometrics are
    /// enabled. Throws `vault_locked: …` if biometrics aren't available
    /// or the LAContext call fails — preserving the existing
    /// extension-side error contract.
    @MainActor
    private static func ensureVaultUnlocked(_ passwordVM: PasswordManagerViewModel) async throws {
        if passwordVM.isUnlocked { return }
        guard passwordVM.isBiometricsAvailable && passwordVM.isBiometricsEnabled else {
            throw CommandError("vault_locked: vault is locked, unlock from the Orchestrator app first")
        }
        do {
            try await passwordVM.unlockWithBiometrics()
        } catch {
            throw CommandError("vault_locked: Touch ID unlock failed (\(error.localizedDescription))")
        }
    }

    @MainActor
    private static func search(req: Request, passwordVM: PasswordManagerViewModel) async throws -> AnyCodable? {
        try await ensureVaultUnlocked(passwordVM)
        let query = (req.args?["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // mode: "url" (default) substring-matches `query` against entry.url —
        // used by the extension's initial domain-scoped picker query.
        // mode: "keyword" matches against title || username || url, mirroring
        // the in-app `filteredEntries` behavior — used when the user types in
        // the picker's filter box and wants to find entries by name (e.g.
        // "aws acme") that aren't reachable via the page's current domain.
        let mode = req.args?["mode"]?.string ?? "url"
        let entries = passwordVM.allEntries
            .filter { !$0.isDeleted }
            .filter { entry in
                guard !query.isEmpty else { return true }
                if mode == "keyword" {
                    let haystack = "\(entry.title) \(entry.username) \(entry.url)".lowercased()
                    let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
                    return tokens.allSatisfy { haystack.contains($0) }
                }
                return entry.url.lowercased().contains(query)
            }
        let payload: [[String: Any]] = entries.map { entry in
            [
                "id": entry.id,
                "title": entry.title,
                "username": entry.username,
                "url": entry.url,
                "hasTOTP": entry.hasTOTP,
            ]
        }
        return AnyCodable(["entries": payload])
    }

    @MainActor
    private static func fill(req: Request, passwordVM: PasswordManagerViewModel) async throws -> AnyCodable? {
        try await ensureVaultUnlocked(passwordVM)
        guard let entryID = req.args?["entry_id"]?.string, !entryID.isEmpty else {
            throw CommandError("entry_id required")
        }
        guard UUID(uuidString: entryID) != nil else {
            throw CommandError("entry_id must be a UUID")
        }
        guard let entry = passwordVM.allEntries.first(where: { $0.id == entryID }), !entry.isDeleted else {
            throw CommandError("entry not found")
        }

        // No Touch ID gate: the vault unlock in the GUI is the auth boundary.
        // If `isUnlocked == true` the user has already authenticated this
        // session; re-prompting on every fill (a) stalls the page, (b) breaks
        // when the user unlocks via password rather than biometrics.

        // Decrypted now, for this one fill (secret fields are sealed in memory).
        var customFieldsMap: [String: String] = [:]
        for field in entry.customFields where !field.isDeleted {
            customFieldsMap[field.key] = passwordVM.reveal(field)
        }

        var payload: [String: Any] = [
            "username": entry.username,
            "password": passwordVM.reveal(.password, of: entry),
            "customFields": customFieldsMap,
        ]
        if let code = passwordVM.totpCode(for: entry) {
            payload["totpCode"] = code
        }
        return AnyCodable(payload)
    }

    @MainActor
    private static func save(req: Request, passwordVM: PasswordManagerViewModel) async throws -> AnyCodable? {
        try await ensureVaultUnlocked(passwordVM)
        guard let title = req.args?["title"]?.string, !title.isEmpty else {
            throw CommandError("title required")
        }
        guard let password = req.args?["password"]?.string, !password.isEmpty else {
            throw CommandError("password required")
        }
        let username = req.args?["username"]?.string ?? ""
        let url = req.args?["url"]?.string ?? ""

        let entry = PasswordEntry(
            title: title,
            username: username,
            passwordSealed: passwordVM.seal(password),
            url: url
        )
        passwordVM.saveEntry(entry)
        if let err = passwordVM.errorMessage {
            // saveEntry posts to errorMessage on failure rather than
            // throwing — surface that here so the extension can show
            // a real error rather than a silent "success".
            throw CommandError("save_failed: \(err)")
        }
        return AnyCodable([
            "id": entry.id,
            "success": true,
        ])
    }
}
