import Foundation
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// Translates between the local `PasswordEntry` and the wire-shape
/// `EncryptedVaultEntry` the phone link carries (which encrypts EVERY
/// sensitive field — title, username, url, notes, totp, custom_fields).
///
/// Local secret fields (password, TOTP secret, notes) are already sealed
/// with the same vault key and the same cipher the wire uses, so they cross
/// verbatim in both directions: sync never decrypts them (except one that
/// arrives in the previous key generation's format, re-sealed on the way
/// in, `VaultKeys.resealed`). Index fields
/// (title, username, url) are plaintext locally and encrypted here. Custom
/// fields travel as ONE encrypted JSON array per entry, so their values are
/// decrypted transiently while that array is built or split.
///
/// The hub never sees plaintext; this codec is the only place that
/// touches both sides of the boundary.
enum VaultEntryCodec {
    /// Parse an ISO8601 timestamp, with or without fractional seconds.
    /// Rows the old Go bridge stamped carry `time.RFC3339Nano` (fractional),
    /// locally-authored ones whole-second ISO8601. A plain
    /// `ISO8601DateFormatter()` rejects fractional seconds, which used to
    /// make every such date fall back to `Date()` — silently rewriting
    /// created/modified dates on each merge.
    static func parseISODate(_ s: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: s) { return d }
        return ISO8601DateFormatter().date(from: s)
    }

    /// Encrypt a `PasswordEntry` for upload. `key` is the vault encryption
    /// key from `VaultDatabase.encryptionKey` — the caller is responsible
    /// for handling the case where the vault is locked (no key available).
    ///
    /// Empty-string sentinel: `title_encrypted` and `password_encrypted` are
    /// required-non-empty by the hub store (`VaultHubStore.upsert`).
    /// We substitute a single space before encrypting so a brand-new entry
    /// with no password round-trips cleanly. `decryptFromServer` strips the
    /// space back out. A typed `encryptionFailed` error path is a follow-up
    /// — surfacing it as a server rejection is tolerable since the caller is
    /// fire-and-forget.
    static func encryptForUpload(_ entry: PasswordEntry, fields: [CustomField], key: VaultKeys) -> EncryptedVaultEntry {
        let formatter = ISO8601DateFormatter()
        let titleEnc = VaultDatabase.encryptField(entry.title.isEmpty ? " " : entry.title, key: key) ?? ""
        // Required non-empty on the wire: an entry without a password sends
        // a sealed " " marker, stripped again on the way back.
        let passwordEnc = entry.passwordSealed ?? VaultDatabase.encryptField(" ", key: key) ?? ""
        let usernameEnc = entry.username.isEmpty ? nil : VaultDatabase.encryptField(entry.username, key: key)
        let urlEnc = entry.url.isEmpty ? nil : VaultDatabase.encryptField(entry.url, key: key)
        let notesEnc = entry.notesSealed
        let totpEnc = entry.totpSecretSealed
        let customJSON = encodeCustomFieldsJSON(fields, key: key)
        let customEnc = customJSON.map { VaultDatabase.encryptField($0, key: key) ?? "" }
        // v2 metadata rides unencrypted: favorite/shared flags, lastUsedAt
        // timestamp, and free-form tags. These are filter inputs and chrome
        // — never credential material — so a peer that hasn't migrated yet
        // can still display the entry without the new fields.
        let tagsForWire: [String]? = entry.tags.isEmpty ? nil : entry.tags
        return EncryptedVaultEntry(
            id: entry.id,
            groupID: nil,
            titleEncrypted: titleEnc,
            usernameEncrypted: usernameEnc,
            urlEncrypted: urlEnc,
            passwordEncrypted: passwordEnc,
            notesEncrypted: notesEnc,
            totpSecretEncrypted: totpEnc,
            totpPeriod: entry.totpPeriod,
            totpDigits: entry.totpDigits,
            customFieldsJSONEncrypted: customEnc,
            rev: 0,
            createdAt: formatter.string(from: entry.createdAt),
            updatedAt: formatter.string(from: entry.modifiedAt),
            deletedAt: entry.deletedAt.map { formatter.string(from: $0) },
            favorite: entry.favorite ? true : nil,
            lastUsedAt: entry.lastUsedAt.map { formatter.string(from: $0) },
            tags: tagsForWire,
            kind: entry.kind == .login ? nil : entry.kind.rawValue
        )
    }

    /// Decrypt an `EncryptedVaultEntry` from the link into a local entry +
    /// custom-field list. Returns nil for any entry that fails to decrypt
    /// (mismatched key, corrupted data) — the caller logs and skips it.
    static func decryptFromServer(_ wire: EncryptedVaultEntry, key: VaultKeys) -> (entry: PasswordEntry, fields: [CustomField])? {
        guard let titleDec = VaultDatabase.decryptField(wire.titleEncrypted, key: key) else { return nil }
        let usernameDec = wire.usernameEncrypted.flatMap { VaultDatabase.decryptField($0, key: key) } ?? ""
        let urlDec = wire.urlEncrypted.flatMap { VaultDatabase.decryptField($0, key: key) } ?? ""
        // Secret fields stay sealed. password_encrypted is required, so an
        // entry without one carries a sealed " " marker: only that marker
        // check opens it (into a local that is dropped at once).
        let passwordSealed: String? = {
            guard !wire.passwordEncrypted.isEmpty,
                  VaultDatabase.decryptField(wire.passwordEncrypted, key: key).map({ $0 != " " && !$0.isEmpty }) == true else {
                return nil
            }
            // A value from a device still on the previous key generation is
            // re-sealed in this vault's format, so nothing local depends on
            // the old key once its window closes.
            return key.resealed(wire.passwordEncrypted)
        }()
        let titleClean = titleDec == " " ? "" : titleDec

        let createdAt = parseISODate(wire.createdAt) ?? Date()
        let modifiedAt = parseISODate(wire.updatedAt) ?? createdAt
        let deletedAt: Date? = wire.deletedAt.flatMap { $0.isEmpty ? nil : parseISODate($0) }

        let lastUsedAt: Date? = wire.lastUsedAt
            .flatMap { $0.isEmpty ? nil : parseISODate($0) }
        let entry = PasswordEntry(
            id: wire.id,
            kind: wire.kind.flatMap(PasswordEntry.Kind.init(rawValue:)) ?? .login,
            title: titleClean,
            username: usernameDec,
            passwordSealed: passwordSealed,
            url: urlDec,
            notesSealed: PasswordEntry.nonEmpty(wire.notesEncrypted).flatMap { key.resealed($0) },
            totpSecretSealed: PasswordEntry.nonEmpty(wire.totpSecretEncrypted).flatMap { key.resealed($0) },
            totpPeriod: wire.totpPeriod ?? 30,
            totpDigits: wire.totpDigits ?? 6,
            icon: nil,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            deletedAt: deletedAt,
            favorite: wire.favorite ?? false,
            lastUsedAt: lastUsedAt,
            tags: wire.tags ?? []
        )

        var fields: [CustomField] = []
        if let cf = wire.customFieldsJSONEncrypted, !cf.isEmpty,
           let json = VaultDatabase.decryptField(cf, key: key),
           let decoded = decodeCustomFieldsJSON(json, entryID: entry.id, key: key) {
            fields = decoded
        }
        return (entry, fields)
    }

    /// Serialise the entry's custom fields into a deterministic JSON string
    /// for inclusion in `custom_fields_json_encrypted`. Returns nil for an
    /// empty list so the wire field stays absent rather than being
    /// `"[]"`-encrypted.
    private static func encodeCustomFieldsJSON(_ fields: [CustomField], key: VaultKeys) -> String? {
        let live = fields.filter { !$0.isDeleted }
        guard !live.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        let dicts: [[String: Any]] = live.map { f in
            var d: [String: Any] = [
                "id": f.id,
                "key": f.key,
                "value": VaultDatabase.decryptField(f.sealedValue, key: key) ?? "",
                "created_at": formatter.string(from: f.createdAt),
                "modified_at": formatter.string(from: f.modifiedAt),
            ]
            // Only written when set, so a plain field's JSON is unchanged.
            if f.isProtected { d["protected"] = true }
            return d
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dicts, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else {
            return nil
        }
        return s
    }

    private static func decodeCustomFieldsJSON(_ json: String, entryID: String, key vaultKey: VaultKeys) -> [CustomField]? {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return arr.compactMap { dict -> CustomField? in
            guard let id = dict["id"] as? String,
                  let key = dict["key"] as? String,
                  let value = dict["value"] as? String else {
                return nil
            }
            let createdAt = (dict["created_at"] as? String).flatMap { parseISODate($0) } ?? Date()
            let modifiedAt = (dict["modified_at"] as? String).flatMap { parseISODate($0) } ?? createdAt
            return CustomField(
                id: id,
                entryId: entryID,
                key: key,
                sealedValue: value.isEmpty ? "" : (VaultDatabase.encryptField(value, key: vaultKey) ?? ""),
                isProtected: (dict["protected"] as? Bool) ?? false,
                createdAt: createdAt,
                modifiedAt: modifiedAt,
                deletedAt: nil
            )
        }
    }
}
