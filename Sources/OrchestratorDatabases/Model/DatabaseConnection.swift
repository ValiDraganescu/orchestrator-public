import Foundation

/// How a connection is labelled and, for `prod`, how strictly it is guarded.
public enum DatabaseEnvironment: String, Codable, CaseIterable, Sendable {
    case local
    case staging
    case prod

    public var title: String {
        switch self {
        case .local: return "Local"
        case .staging: return "Staging"
        case .prod: return "Prod"
        }
    }
}

/// Whether anything may change data through this connection.
public enum WritePolicy: String, Codable, CaseIterable, Sendable {
    /// `default_transaction_read_only = on`: the server refuses every write.
    case readOnly
    /// Writes are allowed, but each one is dry-run first and waits for the
    /// operator to approve it. There is no "always allow".
    case askEachTime
}

/// What the project's agents may do on this connection through the `db_*`
/// tools.
public enum AgentAccess: String, Codable, CaseIterable, Sendable {
    case off
    /// Schema, read-only queries, plans, findings, saved queries.
    case read
    /// `read` plus `db_execute`, each write asking the operator. Never on
    /// `prod` (see `DatabaseConnection.agentsMayExecuteWrites`).
    case readWrite
}

/// libpq's `sslmode` values, with libpq's meaning.
public enum SSLMode: String, Codable, CaseIterable, Sendable {
    case disable
    case prefer
    case require
    case verifyCA = "verify-ca"
    case verifyFull = "verify-full"
}

/// Where the password comes from. The password itself is never stored in
/// `databases.sqlite`.
public enum PasswordSource: Codable, Hashable, Sendable {
    /// No password (trust / peer auth, or a password-less role).
    case none
    /// A Keychain item owned by this connection (`DatabasePasswordVault`).
    case keychain
    /// A variable of one of the project's env sets (`EnvSetVault`).
    case envSet(setID: UUID, variable: String)
    /// `~/.pgpass` (or `$PGPASSFILE`), matched like libpq does.
    case pgpass
}

/// An SSH tunnel the connection goes through: `ssh -N -L` to `host`, then
/// the database host and port as seen from there.
public struct SSHTunnel: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var user: String?
    /// A private key path; nil = the ssh agent / `~/.ssh/config`.
    public var identityFile: String?

    public init(host: String, port: Int = 22, user: String? = nil, identityFile: String? = nil) {
        self.host = host
        self.port = port
        self.user = user
        self.identityFile = identityFile
    }
}

/// One Postgres connection of one project. Connections are per project:
/// there is no app-wide connection list.
public struct DatabaseConnection: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var projectID: UUID
    public var name: String
    public var environment: DatabaseEnvironment
    public var host: String
    public var port: Int
    public var database: String
    public var user: String
    public var passwordSource: PasswordSource
    public var sslMode: SSLMode
    public var sshTunnel: SSHTunnel?
    public var writes: WritePolicy
    public var agentAccess: AgentAccess
    /// Schemas shown in the tree; empty = every non-system schema.
    public var schemas: [String]
    public var createdAt: Date
    /// Set when an agent added the connection (`db_connection_add`): it
    /// waits for the operator to choose where its password comes from, and
    /// nothing connects through it until then. Saving it from the
    /// connection sheet clears it.
    public var awaitingAuthentication: AgentOrigin?

    public init(id: UUID = UUID(), projectID: UUID, name: String, environment: DatabaseEnvironment = .local,
                host: String = "localhost", port: Int = 5432, database: String, user: String,
                passwordSource: PasswordSource = .keychain, sslMode: SSLMode = .prefer, sshTunnel: SSHTunnel? = nil,
                writes: WritePolicy? = nil, agentAccess: AgentAccess = .read, schemas: [String] = [], createdAt: Date = Date(),
                awaitingAuthentication: AgentOrigin? = nil) {
        self.id = id
        self.projectID = projectID
        self.name = name
        self.environment = environment
        self.host = host
        self.port = port
        self.database = database
        self.user = user
        self.passwordSource = passwordSource
        self.sslMode = sslMode
        self.sshTunnel = sshTunnel
        self.writes = writes ?? (environment == .prod ? .readOnly : .askEachTime)
        self.agentAccess = agentAccess
        self.schemas = schemas
        self.createdAt = createdAt
        self.awaitingAuthentication = awaitingAuthentication
    }

    /// Agents may run `db_execute` here: never on prod, only when writes
    /// are allowed at all and the connection grants agents write access.
    /// On prod an agent's change is delivered as an Inbox item instead.
    public var agentsMayExecuteWrites: Bool {
        environment != .prod && writes == .askEachTime && agentAccess == .readWrite
    }

    /// Agents may read here (schema, read-only queries, plans, findings).
    public var agentsMayRead: Bool { agentAccess != .off }

    /// `postgres://user@host:port/db` for display (never a password).
    public var displayURL: String {
        "postgres://\(user)@\(host):\(port)/\(database)"
    }
}
