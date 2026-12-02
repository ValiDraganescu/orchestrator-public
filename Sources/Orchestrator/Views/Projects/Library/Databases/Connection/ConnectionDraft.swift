import Foundation
import OrchestratorDatabases

/// The connection sheet's fields: a new connection (`existing == nil`) or
/// an edit. Identifiable so it drives the hoisted `.sheet(item:)`.
struct ConnectionDraft: Identifiable, Equatable {
    enum PasswordKind: String, CaseIterable, Identifiable {
        case keychain, envSet, pgpass, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .keychain: return "Keychain"
            case .envSet: return "Env set"
            case .pgpass: return "~/.pgpass"
            case .none: return "None"
            }
        }
        var detail: String {
            switch self {
            case .keychain: return "saved for this connection"
            case .envSet: return "a variable of the project"
            case .pgpass: return "matched like libpq"
            case .none: return "trust / peer auth"
            }
        }
    }

    let id: UUID
    let projectID: UUID
    var existing: DatabaseConnection?
    var url = ""
    var name = "local"
    var environment: DatabaseEnvironment = .local
    var host = "localhost"
    var port = "5432"
    var database = ""
    var user = ""
    var passwordKind: PasswordKind = .keychain
    /// Typed for the Keychain; empty on an edit keeps the stored one.
    var password = ""
    var envSetID: UUID?
    var envVariable = ""
    var sslMode: SSLMode = .prefer
    var useTunnel = false
    var tunnelHost = ""
    var tunnelPort = "22"
    var tunnelUser = ""
    var tunnelIdentity = ""
    var writes: WritePolicy = .askEachTime
    var agentAccess: AgentAccess = .read
    var schemas = ""
    /// Where a prefilled URL came from (`.env · DATABASE_URL`).
    var detectedFrom: String?

    /// The agent that added the connection, while it waits for its
    /// authentication (saving the sheet sets it up).
    var addedBy: AgentOrigin? { existing?.awaitingAuthentication }

    static func new(projectID: UUID) -> ConnectionDraft {
        ConnectionDraft(id: UUID(), projectID: projectID)
    }

    init(id: UUID, projectID: UUID) {
        self.id = id
        self.projectID = projectID
    }

    init(_ c: DatabaseConnection) {
        id = c.id
        projectID = c.projectID
        existing = c
        name = c.name
        environment = c.environment
        host = c.host
        port = String(c.port)
        database = c.database
        user = c.user
        switch c.passwordSource {
        case .keychain: passwordKind = .keychain
        case .envSet(let setID, let variable):
            passwordKind = .envSet
            envSetID = setID
            envVariable = variable
        case .pgpass: passwordKind = .pgpass
        case .none: passwordKind = c.awaitingAuthentication == nil ? .none : .keychain
        }
        sslMode = c.sslMode
        if let t = c.sshTunnel {
            useTunnel = true
            tunnelHost = t.host
            tunnelPort = String(t.port)
            tunnelUser = t.user ?? ""
            tunnelIdentity = t.identityFile ?? ""
        }
        writes = c.writes
        agentAccess = c.agentAccess
        schemas = c.schemas.joined(separator: ", ")
    }

    /// Fills the fields from a pasted URL; false when it isn't one.
    @discardableResult
    mutating func apply(url text: String) -> Bool {
        guard let parsed = PostgresURL.parse(text) else { return false }
        host = parsed.host
        port = String(parsed.port)
        database = parsed.database
        user = parsed.user
        if let ssl = parsed.sslMode { sslMode = ssl }
        if let pw = parsed.password, !pw.isEmpty {
            passwordKind = .keychain
            password = pw
        }
        if existing == nil, name == "local" || name.isEmpty, !parsed.database.isEmpty {
            name = environment == .local ? "local" : parsed.database
        }
        return true
    }

    /// Prod starts guarded: read-only writes, agents read.
    mutating func setEnvironment(_ env: DatabaseEnvironment) {
        environment = env
        if env == .prod {
            if existing == nil { writes = .readOnly }
            if agentAccess == .readWrite { agentAccess = .read }
        }
    }

    var problems: [String] {
        var out: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a name") }
        if host.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a host") }
        if Int(port) == nil { out.append("a port number") }
        if database.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a database") }
        if user.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a user") }
        if passwordKind == .envSet && (envSetID == nil || envVariable.isEmpty) { out.append("an env set variable") }
        if useTunnel && tunnelHost.trimmingCharacters(in: .whitespaces).isEmpty { out.append("the SSH host") }
        return out
    }

    var connection: DatabaseConnection {
        let source: PasswordSource
        switch passwordKind {
        case .keychain: source = .keychain
        case .envSet: source = envSetID.map { .envSet(setID: $0, variable: envVariable) } ?? .none
        case .pgpass: source = .pgpass
        case .none: source = .none
        }
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let tunnel = useTunnel ? SSHTunnel(host: trim(tunnelHost), port: Int(tunnelPort) ?? 22,
                                           user: trim(tunnelUser).isEmpty ? nil : trim(tunnelUser),
                                           identityFile: trim(tunnelIdentity).isEmpty ? nil : (trim(tunnelIdentity) as NSString).expandingTildeInPath) : nil
        return DatabaseConnection(
            id: id, projectID: projectID, name: trim(name), environment: environment, host: trim(host), port: Int(port) ?? 5432,
            database: trim(database), user: trim(user), passwordSource: source, sslMode: sslMode, sshTunnel: tunnel,
            writes: writes, agentAccess: environment == .prod && agentAccess == .readWrite ? .read : agentAccess,
            schemas: schemas.split(separator: ",").map { trim(String($0)) }.filter { !$0.isEmpty },
            createdAt: existing?.createdAt ?? Date()
        )
    }
}
