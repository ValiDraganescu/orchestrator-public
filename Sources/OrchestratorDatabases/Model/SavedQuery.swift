import Foundation

/// One parameter of a saved query: `:customer_id` or `$1`, with the type
/// the server reported for it (`pg_prepared_statements.parameter_types`).
public struct QueryParameter: Codable, Hashable, Sendable, Identifiable {
    /// `customer_id` for `:customer_id`, `1` for `$1`.
    public var name: String
    /// Postgres type name (`uuid`, `timestamptz`, `billing.invoice_status`);
    /// nil until the server has been asked.
    public var type: String?
    public var id: String { name }

    public init(name: String, type: String? = nil) {
        self.name = name
        self.type = type
    }
}

/// A named set of values for a saved query's parameters. A nil value is
/// SQL NULL.
public struct QueryPreset: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var values: [String: String?]

    public init(id: UUID = UUID(), name: String, values: [String: String?]) {
        self.id = id
        self.name = name
        self.values = values
    }
}

/// Who wrote or last changed a saved query.
public enum QueryAuthor: Codable, Hashable, Sendable {
    case user
    /// An agent: its terminal name and, when known, the project it ran in.
    case agent(name: String, project: String?)

    public var label: String {
        switch self {
        case .user: return "you"
        case .agent(let name, let project):
            if let project { return "\(name) (\(project))" }
            return name
        }
    }
}

/// A saved query: a `.sql` file under the project's
/// `.orchestrator/queries/` (so it travels with the repo), with a comment
/// header carrying its metadata (`SavedQueryFile`). Presets live in
/// `databases.sqlite`, not in the file: they hold values.
public struct SavedQuery: Codable, Hashable, Sendable, Identifiable {
    /// The file's path relative to `.orchestrator/queries/`, without
    /// `.sql`: `support/customer-invoices`. Stable id.
    public var id: String
    public var name: String
    /// The folder shown in the list (`Support`); nil = top level.
    public var folder: String?
    public var description: String?
    /// The connection it is meant for, by name; nil = whichever is open.
    public var connectionName: String?
    public var sql: String
    public var parameters: [QueryParameter]
    public var author: QueryAuthor
    public var updatedAt: Date

    public init(id: String, name: String, folder: String? = nil, description: String? = nil, connectionName: String? = nil,
                sql: String, parameters: [QueryParameter] = [], author: QueryAuthor = .user, updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.folder = folder
        self.description = description
        self.connectionName = connectionName
        self.sql = sql
        self.parameters = parameters
        self.author = author
        self.updatedAt = updatedAt
    }
}

/// One earlier text of a saved query, kept on every change (by you or an
/// agent) so any change can be undone. Never deleted programmatically.
public struct SavedQueryVersion: Codable, Hashable, Sendable, Identifiable {
    public var id: Int64
    public var projectID: UUID
    public var queryID: String
    /// The whole file as it was before the change.
    public var fileText: String
    public var author: QueryAuthor
    public var savedAt: Date

    public init(id: Int64, projectID: UUID, queryID: String, fileText: String, author: QueryAuthor, savedAt: Date) {
        self.id = id
        self.projectID = projectID
        self.queryID = queryID
        self.fileText = fileText
        self.author = author
        self.savedAt = savedAt
    }
}
