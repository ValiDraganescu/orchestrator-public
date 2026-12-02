import Foundation

/// Represents a group (folder) in the vault database
final class PasswordGroup: Identifiable, Equatable, Hashable {
    let id: String
    var title: String
    var parentId: String?
    var icon: String?
    var createdAt: Date
    var modifiedAt: Date
    var deletedAt: Date?

    /// Child entries (populated by ViewModel, not stored)
    var entries: [PasswordEntry] = []

    /// Child groups (populated by ViewModel, not stored)
    var groups: [PasswordGroup] = []

    /// Parent group reference (populated by ViewModel, not stored)
    weak var parent: PasswordGroup?

    init(
        id: String = UUID().uuidString,
        title: String = "",
        parentId: String? = nil,
        icon: String? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.parentId = parentId
        self.icon = icon
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
    }

    /// Whether this is the root group (no parent)
    var isRoot: Bool {
        parentId == nil
    }

    /// Whether this group is soft-deleted
    var isDeleted: Bool {
        deletedAt != nil
    }

    /// Mark the group as modified
    func touch() {
        modifiedAt = Date()
    }

    /// Soft delete the group
    func softDelete() {
        deletedAt = Date()
        modifiedAt = Date()
    }

    /// Restore a soft-deleted group
    func restore() {
        deletedAt = nil
        modifiedAt = Date()
    }

    // MARK: - Equatable

    static func == (lhs: PasswordGroup, rhs: PasswordGroup) -> Bool {
        lhs.id == rhs.id
    }

    // MARK: - Hashable

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Database Record Conversion

extension PasswordGroup {
    /// Column names for database operations
    enum Columns {
        static let id = "id"
        static let title = "title"
        static let parentId = "parent_id"
        static let icon = "icon"
        static let createdAt = "created_at"
        static let modifiedAt = "modified_at"
        static let deletedAt = "deleted_at"
    }

    /// Create from database row
    convenience init(row: [String: Any]) throws {
        guard let id = row[Columns.id] as? String,
              let title = row[Columns.title] as? String,
              let createdAtStr = row[Columns.createdAt] as? String,
              let modifiedAtStr = row[Columns.modifiedAt] as? String else {
            throw VaultError.corruptedData("Invalid group row data")
        }

        let dateFormatter = ISO8601DateFormatter()

        guard let createdAt = dateFormatter.date(from: createdAtStr),
              let modifiedAt = dateFormatter.date(from: modifiedAtStr) else {
            throw VaultError.corruptedData("Invalid date format in group")
        }

        var deletedAt: Date? = nil
        if let deletedAtStr = row[Columns.deletedAt] as? String {
            deletedAt = dateFormatter.date(from: deletedAtStr)
        }

        self.init(
            id: id,
            title: title,
            parentId: row[Columns.parentId] as? String,
            icon: row[Columns.icon] as? String,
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
            Columns.title: title,
            Columns.parentId: parentId,
            Columns.icon: icon,
            Columns.createdAt: dateFormatter.string(from: createdAt),
            Columns.modifiedAt: dateFormatter.string(from: modifiedAt),
            Columns.deletedAt: deletedAt.map { dateFormatter.string(from: $0) }
        ]
    }
}

// MARK: - Factory Methods

extension PasswordGroup {
    /// Create a root group for a new vault
    static func createRoot() -> PasswordGroup {
        PasswordGroup(
            id: "root",
            title: "Root",
            parentId: nil
        )
    }
}
