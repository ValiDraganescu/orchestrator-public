import Foundation

/// Represents a custom key-value field for a password entry
/// Used for filling arbitrary form fields by HTML element ID
public final class CustomField: Identifiable, Equatable, Hashable {
    public let id: String
    public var entryId: String
    public var key: String      // HTML element ID (e.g., "account")
    /// Ciphertext of the value ("" when empty). Plaintext only through
    /// `PasswordManagerViewModel.reveal(_:)`, never stored back here.
    public var sealedValue: String
    /// A secret row (a second password, a PIN, a recovery code): masked in
    /// every view, revealed on demand, copied to the clearing clipboard.
    /// The value is encrypted either way; this only changes how it shows.
    public var isProtected: Bool
    public var createdAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString,
        entryId: String,
        key: String = "",
        sealedValue: String = "",
        isProtected: Bool = false,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.entryId = entryId
        self.key = key
        self.sealedValue = sealedValue
        self.isProtected = isProtected
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
    }

    /// Whether this field is soft-deleted
    public var isDeleted: Bool {
        deletedAt != nil
    }

    /// Mark the field as modified
    public func touch() {
        modifiedAt = Date()
    }

    /// Soft delete the field
    public func softDelete() {
        deletedAt = Date()
        modifiedAt = Date()
    }

    /// Restore a soft-deleted field
    public func restore() {
        deletedAt = nil
        modifiedAt = Date()
    }

    // MARK: - Equatable

    public static func == (lhs: CustomField, rhs: CustomField) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: - Hashable

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Database Record Conversion

extension CustomField {
    /// Column names for database operations
    enum Columns {
        static let id = "id"
        static let entryId = "entry_id"
        static let key = "field_key"
        static let value = "field_value"
        static let isProtected = "is_protected"
        static let createdAt = "created_at"
        static let modifiedAt = "modified_at"
        static let deletedAt = "deleted_at"
    }

    /// Create from database row
    convenience init(row: [String: Any]) throws {
        guard let id = row[Columns.id] as? String,
              let entryId = row[Columns.entryId] as? String,
              let key = row[Columns.key] as? String,
              let createdAtStr = row[Columns.createdAt] as? String,
              let modifiedAtStr = row[Columns.modifiedAt] as? String else {
            throw VaultError.corruptedData("Invalid custom field row data")
        }

        let dateFormatter = ISO8601DateFormatter()

        guard let createdAt = dateFormatter.date(from: createdAtStr),
              let modifiedAt = dateFormatter.date(from: modifiedAtStr) else {
            throw VaultError.corruptedData("Invalid date format in custom field")
        }

        var deletedAt: Date? = nil
        if let deletedAtStr = row[Columns.deletedAt] as? String {
            deletedAt = dateFormatter.date(from: deletedAtStr)
        }

        self.init(
            id: id,
            entryId: entryId,
            key: key,
            sealedValue: row[Columns.value] as? String ?? "",
            isProtected: ((row[Columns.isProtected] as? Int) ?? 0) != 0,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            deletedAt: deletedAt
        )
    }

    /// Convert to dictionary for database insertion
    func toDictionary() -> [String: Any?] {
        let dateFormatter = ISO8601DateFormatter()
        return [
            Columns.id: id,
            Columns.entryId: entryId,
            Columns.key: key,
            Columns.value: sealedValue,
            Columns.isProtected: isProtected ? 1 : 0,
            Columns.createdAt: dateFormatter.string(from: createdAt),
            Columns.modifiedAt: dateFormatter.string(from: modifiedAt),
            Columns.deletedAt: deletedAt.map { dateFormatter.string(from: $0) }
        ]
    }
}
