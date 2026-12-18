import Foundation

/// Represents a password entry in the vault database
/// Supports TOTP (RFC 6238) for two-factor authentication
///
/// **Secret fields stay sealed in memory.** `passwordSealed`,
/// `totpSecretSealed` and `notesSealed` hold the vault's ciphertext (as
/// stored in `vault.sqlite` and sent over the Phone link), never plaintext.
/// Plaintext comes only from `PasswordManagerViewModel.reveal…` at the
/// moment it's needed (eye, copy, fill, edit), and is never stored back
/// here. Title, username and URL are index fields: plaintext, for the list,
/// search and site matching.
public final class PasswordEntry: Identifiable, Equatable, Hashable {
    /// What a vault item is. Logins are the Passwords list; the age kinds
    /// are the Age tools' keys (see `AgeKeys`), stored as entries so they
    /// sync with the iPhone like everything else, and never shown in the
    /// list, search, dashboard or extension fill.
    public enum Kind: String, Sendable {
        case login
        /// An age key pair: title = name, username = public key (`age1…` or `age1pq1…`),
        /// password = the sealed secret key (`AGE-SECRET-KEY-1…` / `AGE-SECRET-KEY-PQ-1…`).
        case ageIdentity = "age_identity"
        /// Someone else's age public key: title = name, username = key.
        case ageRecipient = "age_recipient"
    }

    public let id: String
    public var kind: Kind
    public var title: String
    public var username: String
    /// Ciphertext of the password; nil when there is none.
    public var passwordSealed: String?
    public var url: String
    /// Ciphertext of the notes; nil when there are none.
    public var notesSealed: String?
    /// Ciphertext of the TOTP secret; nil when TOTP is off.
    public var totpSecretSealed: String?
    public var totpPeriod: Int
    public var totpDigits: Int
    public var icon: String?
    public var createdAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?

    /// Number of file attachments on this entry.
    public var attachmentCount: Int

    /// The entry's attachments (metadata; the bytes stay sealed in the
    /// vault). Hydrated by `PasswordManagerViewModel.loadData`.
    public var attachments: [PasswordAttachment] = []

    /// Custom key-value fields for filling arbitrary form fields by HTML element ID
    public var customFields: [CustomField] = []

    /// Dashboard health, set by `computePasswordHealth` at load: never the
    /// password itself. Equal fingerprints mean a reused password.
    public var passwordIsWeak: Bool = false
    public var passwordFingerprint: Data?

    /// User-toggled "favorite" flag. Drives the Favorites sidebar scope.
    public var favorite: Bool

    /// Timestamp of the most recent credential read (copy username / password /
    /// TOTP, or URL launch). Drives the Recently Used sidebar scope. `nil`
    /// for entries that have never been touched since the column was added.
    public var lastUsedAt: Date?

    /// Free-form user tags. Stored as a JSON string in the DB so we don't
    /// have to maintain a junction table just for chrome.
    public var tags: [String]

    /// Latest server Rev stamped on this row by the most recent successful
    /// merge-aware pull that wrote it (PRD_20). Zero on rows that have only
    /// ever lived locally or that predate the v3 schema migration; bumped
    /// by `PullMerge.apply` when a server entry's rev outranks the local.
    public var rev: Int64

    /// Sentinel for "this row has a local mutation that has not yet been
    /// successfully pushed to the hub." Reserved for PRD_20 TASK_3 — this
    /// task does NOT consult or update it. Round-trips through SQLite so
    /// TASK_3 can layer on without another schema bump.
    public var pendingPush: Bool

    public init(
        id: String = UUID().uuidString,
        kind: Kind = .login,
        title: String = "",
        username: String = "",
        passwordSealed: String? = nil,
        url: String = "",
        notesSealed: String? = nil,
        totpSecretSealed: String? = nil,
        totpPeriod: Int = 30,
        totpDigits: Int = 6,
        icon: String? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        deletedAt: Date? = nil,
        attachmentCount: Int = 0,
        favorite: Bool = false,
        lastUsedAt: Date? = nil,
        tags: [String] = [],
        rev: Int64 = 0,
        pendingPush: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.username = username
        self.passwordSealed = passwordSealed
        self.url = url
        self.notesSealed = notesSealed
        self.totpSecretSealed = totpSecretSealed
        self.totpPeriod = totpPeriod
        self.totpDigits = totpDigits
        self.icon = icon
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
        self.attachmentCount = attachmentCount
        self.favorite = favorite
        self.lastUsedAt = lastUsedAt
        self.tags = tags
        self.rev = rev
        self.pendingPush = pendingPush
    }

    /// Mark this entry as just-used by stamping `lastUsedAt`. Does NOT
    /// touch `modifiedAt` — usage and editing are independent concerns.
    public func markUsedNow() {
        lastUsedAt = Date()
    }

    /// Whether this entry has TOTP configured
    public var hasTOTP: Bool { !(totpSecretSealed ?? "").isEmpty }

    public var hasPassword: Bool { !(passwordSealed ?? "").isEmpty }

    public var hasNotes: Bool { !(notesSealed ?? "").isEmpty }

    /// Whether this entry is soft-deleted
    public var isDeleted: Bool {
        deletedAt != nil
    }

    /// Mark the entry as modified
    public func touch() {
        modifiedAt = Date()
    }

    /// Soft delete the entry
    public func softDelete() {
        deletedAt = Date()
        modifiedAt = Date()
    }

    /// Restore a soft-deleted entry
    public func restore() {
        deletedAt = nil
        modifiedAt = Date()
    }

    // MARK: - Equatable

    public static func == (lhs: PasswordEntry, rhs: PasswordEntry) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: - Hashable

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Database Record Conversion

extension PasswordEntry {
    /// Column names for database operations
    enum Columns {
        static let id = "id"
        static let title = "title"
        static let username = "username"
        static let password = "password"
        static let url = "url"
        static let notes = "notes"
        static let totpSecret = "totp_secret"
        static let totpPeriod = "totp_period"
        static let totpDigits = "totp_digits"
        static let icon = "icon"
        static let createdAt = "created_at"
        static let modifiedAt = "modified_at"
        static let deletedAt = "deleted_at"
        static let favorite = "favorite"
        static let lastUsedAt = "last_used_at"
        static let tagsJSON = "tags_json"
        /// Retired 0/1 flag ("Shared with Orchestrator"), always written 0.
        /// Which projects may use an entry is Mac-side state now
        /// (`VaultShares`, "Shared with projects").
        static let sharedWithOrchestrator = "shared_with_orchestrator"
        static let rev = "rev"
        static let pendingPush = "pending_push"
        static let kind = "kind"
    }

    /// Create from database row
    convenience init(row: [String: Any]) throws {
        guard let id = row[Columns.id] as? String,
              let title = row[Columns.title] as? String,
              let createdAtStr = row[Columns.createdAt] as? String,
              let modifiedAtStr = row[Columns.modifiedAt] as? String else {
            throw VaultError.corruptedData("Invalid entry row data")
        }

        let dateFormatter = ISO8601DateFormatter()

        guard let createdAt = dateFormatter.date(from: createdAtStr),
              let modifiedAt = dateFormatter.date(from: modifiedAtStr) else {
            throw VaultError.corruptedData("Invalid date format in entry")
        }

        var deletedAt: Date? = nil
        if let deletedAtStr = row[Columns.deletedAt] as? String {
            deletedAt = dateFormatter.date(from: deletedAtStr)
        }

        let favorite = ((row[Columns.favorite] as? Int) ?? 0) != 0
        let lastUsedAt: Date? = (row[Columns.lastUsedAt] as? String)
            .flatMap { $0.isEmpty ? nil : dateFormatter.date(from: $0) }
        let tags = Self.decodeTags(row[Columns.tagsJSON] as? String)
        let rev: Int64 = Int64((row[Columns.rev] as? Int) ?? 0)
        let pendingPush = ((row[Columns.pendingPush] as? Int) ?? 0) != 0

        self.init(
            id: id,
            kind: (row[Columns.kind] as? String).flatMap(Kind.init(rawValue:)) ?? .login,
            title: title,
            username: row[Columns.username] as? String ?? "",
            passwordSealed: Self.nonEmpty(row[Columns.password] as? String),
            url: row[Columns.url] as? String ?? "",
            notesSealed: Self.nonEmpty(row[Columns.notes] as? String),
            totpSecretSealed: Self.nonEmpty(row[Columns.totpSecret] as? String),
            totpPeriod: (row[Columns.totpPeriod] as? Int) ?? 30,
            totpDigits: (row[Columns.totpDigits] as? Int) ?? 6,
            icon: row[Columns.icon] as? String,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            deletedAt: deletedAt,
            favorite: favorite,
            lastUsedAt: lastUsedAt,
            tags: tags,
            rev: rev,
            pendingPush: pendingPush
        )
    }

    /// Convert to dictionary for database insertion
    func toDictionary() -> [String: Any?] {
        let dateFormatter = ISO8601DateFormatter()
        return [
            Columns.id: id,
            Columns.title: title,
            Columns.username: username,
            Columns.password: passwordSealed ?? "",
            Columns.url: url,
            Columns.notes: notesSealed ?? "",
            Columns.totpSecret: totpSecretSealed,
            Columns.totpPeriod: totpPeriod,
            Columns.totpDigits: totpDigits,
            Columns.icon: icon,
            Columns.createdAt: dateFormatter.string(from: createdAt),
            Columns.modifiedAt: dateFormatter.string(from: modifiedAt),
            Columns.deletedAt: deletedAt.map { dateFormatter.string(from: $0) },
            Columns.favorite: favorite ? 1 : 0,
            Columns.lastUsedAt: lastUsedAt.map { dateFormatter.string(from: $0) },
            Columns.tagsJSON: PasswordEntry.encodeTags(tags),
            Columns.sharedWithOrchestrator: 0,
            Columns.rev: Int(rev),
            Columns.pendingPush: pendingPush ? 1 : 0,
            Columns.kind: kind.rawValue
        ]
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    /// Round-trip the user's tags through a JSON array of strings. Empty
    /// → `nil` so the column stays SQL NULL rather than `"[]"`.
    static func encodeTags(_ tags: [String]) -> String? {
        let cleaned = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: cleaned, options: []),
              let s = String(data: data, encoding: .utf8) else {
            return nil
        }
        return s
    }

    static func decodeTags(_ json: String?) -> [String] {
        guard let json, !json.isEmpty,
              let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return arr
    }
}
