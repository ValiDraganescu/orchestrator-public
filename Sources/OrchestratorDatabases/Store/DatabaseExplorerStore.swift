import Foundation
import Combine
import OrchestratorCore
import OrchestratorShared

/// A connection's live state as the UI shows it.
public enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected(serverVersion: String)
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// Which of a connection's two sessions a statement runs on. The console
/// gets its own so a long query of yours never blocks an agent's read, a
/// capture's reading or a schema refresh (and the other way round).
public enum SessionRole: Hashable, Sendable {
    case console
    case background
}

/// The Databases tool window for every project: connections (per project), their
/// open sessions, the schema cache, and the published state of the Inbox,
/// write approvals, findings and captures. One per app, owned by
/// `OrchestratorApp`, injected as an `@EnvironmentObject`.
///
/// Feature areas extend it in their own files (`DatabaseExplorerStore+…`);
/// all published state is declared here so extensions only add behaviour.
/// Published state changes on main; Postgres I/O runs off main inside the
/// sessions.
@MainActor
public final class DatabaseExplorerStore: ObservableObject {
    public let repository: DatabasesRepository?
    public let connector: DatabaseConnector

    /// Connections per project, in the order the operator sees them.
    @Published public private(set) var connections: [UUID: [DatabaseConnection]] = [:]
    @Published public private(set) var status: [UUID: ConnectionStatus] = [:]
    /// Introspection per connection (`refreshSchema`).
    @Published public private(set) var schemas: [UUID: SchemaSnapshot] = [:]
    @Published public private(set) var schemaErrors: [UUID: String] = [:]

    /// Open Inbox items per project (`+Inbox`).
    @Published public internal(set) var inbox: [UUID: [InboxItem]] = [:]
    /// Pending write approvals per project (`+Approvals`). The UI presents
    /// the first one of the current project.
    @Published public internal(set) var pendingApprovals: [UUID: [WriteApproval]] = [:]
    /// Approved writes running, or finished and not yet closed, per
    /// project (`+AgentWork`). The approval sheet shows these before the
    /// next pending one.
    @Published public internal(set) var approvalRuns: [UUID: [ApprovalRun]] = [:]
    /// Findings per project (`+Findings`).
    @Published public internal(set) var findings: [UUID: [DatabaseFinding]] = [:]
    /// Captures per project, newest first (`+Captures`).
    @Published public internal(set) var captures: [UUID: [Capture]] = [:]
    /// Saved queries per project, read from `.orchestrator/queries/`
    /// (`+SavedQueries`).
    @Published public internal(set) var savedQueries: [UUID: [SavedQuery]] = [:]

    /// The project's main checkout path, for saved query files. Set by the
    /// app (`TerminalStore` knows it); nil → saved queries are unavailable.
    public var projectRoot: (UUID) -> String? = { _ in nil }
    /// The project's display name (Inbox origin labels, agent briefs).
    public var projectName: (UUID) -> String? = { _ in nil }
    /// Opens the project's DB agent (`orc-db`), starting it when none is
    /// open. Set by the app (`DatabaseWiring.configure`).
    public var openDBAgent: ((UUID) -> Void)?
    /// Opens / starts the project's DB agent and sends it the text (the
    /// console's "Send to DB agent").
    public var sendToDBAgent: ((UUID, String) -> Void)?

    /// Per-project, in-memory navigation of the Databases item (open
    /// consoles, the picked connection, the selected object). Navigation
    /// belongs to the place: each project keeps its own.
    private var workspaces: [UUID: DatabaseWorkspace] = [:]

    private var sessions: [SessionKey: DatabaseSession] = [:]
    private var connecting: [SessionKey: Task<DatabaseSession, Error>] = [:]

    private struct SessionKey: Hashable {
        var connectionID: UUID
        var role: SessionRole
    }

    public init(repository: DatabasesRepository?, connector: DatabaseConnector) {
        self.repository = repository
        self.connector = connector
        try? repository?.expirePendingApprovals()
    }

    /// The app's store: `databases.sqlite` in App Support, the real
    /// Postgres connector.
    public static func live() -> DatabaseExplorerStore {
        let repository: DatabasesRepository?
        do {
            repository = try DatabasesRepository()
        } catch {
            Log.info("databases.sqlite: \(error.localizedDescription)")
            repository = nil
        }
        return DatabaseExplorerStore(repository: repository, connector: PostgresConnector())
    }

    // MARK: - Workspaces

    public func workspace(for projectID: UUID) -> DatabaseWorkspace {
        if let w = workspaces[projectID] { return w }
        let w = DatabaseWorkspace(projectID: projectID)
        workspaces[projectID] = w
        return w
    }

    // MARK: - Connections

    /// Loads the project's connections (and everything else it has) once.
    public func load(projectID: UUID) {
        guard connections[projectID] == nil else { return }
        connections[projectID] = (try? repository?.connections(projectID: projectID)) ?? []
        loadInbox(projectID: projectID)
        loadApprovals(projectID: projectID)
        loadFindings(projectID: projectID)
        loadCaptures(projectID: projectID)
        reloadSavedQueries(projectID: projectID)
    }

    public func connections(of projectID: UUID) -> [DatabaseConnection] {
        load(projectID: projectID)
        return connections[projectID] ?? []
    }

    public func connection(_ id: UUID) -> DatabaseConnection? {
        connections.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// The connection of a project by name (agents address them by name),
    /// case-insensitively; a single connection is the default.
    public func connection(named name: String?, projectID: UUID) -> DatabaseConnection? {
        let all = connections(of: projectID)
        guard let name, !name.isEmpty else { return all.count == 1 ? all.first : nil }
        return all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? UUID(uuidString: name).flatMap { id in all.first { $0.id == id } }
    }

    public func save(_ connection: DatabaseConnection) {
        var list = connections(of: connection.projectID)
        if let i = list.firstIndex(where: { $0.id == connection.id }) {
            let previous = list[i]
            list[i] = connection
            if previous.host != connection.host || previous.port != connection.port || previous.database != connection.database
                || previous.user != connection.user || previous.sslMode != connection.sslMode || previous.sshTunnel != connection.sshTunnel
                || previous.passwordSource != connection.passwordSource || previous.writes != connection.writes {
                disconnect(connection.id)
            }
        } else {
            list.append(connection)
        }
        connections[connection.projectID] = list
        for (i, c) in list.enumerated() { try? repository?.upsert(c, sort: i) }
    }

    public func delete(_ connectionID: UUID) {
        guard let c = connection(connectionID) else { return }
        disconnect(connectionID)
        connections[c.projectID]?.removeAll { $0.id == connectionID }
        schemas[connectionID] = nil
        status[connectionID] = nil
        try? repository?.deleteConnection(connectionID)
        DatabasePasswords.deleteKeychainPassword(connectionID: connectionID)
    }

    // MARK: - Sessions

    /// The open session for a connection and role, connecting first if
    /// needed. Concurrent callers share one connect.
    public func session(_ connectionID: UUID, role: SessionRole = .console) async throws -> DatabaseSession {
        let key = SessionKey(connectionID: connectionID, role: role)
        if let s = sessions[key], !s.isClosed { return s }
        if let pending = connecting[key] { return try await pending.value }
        guard let config = connection(connectionID) else { throw DatabaseClientError("Unknown connection.") }
        if let origin = config.awaitingAuthentication {
            let message = "\(config.name) was added by \(origin.name) and waits for its authentication: Edit… it in the Databases tool window and choose where the password comes from."
            status[connectionID] = .failed(message)
            throw DatabaseClientError(message)
        }
        if role == .console || status[connectionID] == nil || status[connectionID] == .disconnected {
            status[connectionID] = .connecting
        }
        let connector = self.connector
        let task = Task<DatabaseSession, Error> {
            let password = try await Task.detached { try DatabasePasswords.resolve(config) }.value
            return try await connector.connect(config, password: password)
        }
        connecting[key] = task
        defer { connecting[key] = nil }
        do {
            let s = try await task.value
            sessions[key] = s
            status[connectionID] = .connected(serverVersion: s.serverVersion)
            return s
        } catch {
            status[connectionID] = .failed(error.localizedDescription)
            throw error
        }
    }

    public func connect(_ connectionID: UUID) {
        Task {
            _ = try? await session(connectionID, role: .console)
            if schemas[connectionID] == nil { await refreshSchema(connectionID) }
        }
    }

    public func disconnect(_ connectionID: UUID) {
        for role in [SessionRole.console, .background] {
            let key = SessionKey(connectionID: connectionID, role: role)
            if let s = sessions.removeValue(forKey: key) { Task { await s.close() } }
            connecting.removeValue(forKey: key)?.cancel()
        }
        status[connectionID] = .disconnected
    }

    /// Runs SQL as-is on one of the connection's sessions. The guards
    /// (read-only, approvals) are the callers' job: this is the raw path.
    /// A dropped session is reopened once.
    public func execute(_ sql: String, on connectionID: UUID, role: SessionRole = .console, rowLimit: Int? = 500) async throws -> QueryRun {
        let s = try await session(connectionID, role: role)
        do {
            return try await s.run(sql, rowLimit: rowLimit)
        } catch let error as DatabaseClientError where s.isClosed {
            sessions[SessionKey(connectionID: connectionID, role: role)] = nil
            Log.info("databases: session dropped (\(error.message)), reconnecting")
            let fresh = try await session(connectionID, role: role)
            return try await fresh.run(sql, rowLimit: rowLimit)
        }
    }

    /// Runs a read-only script inside `BEGIN READ ONLY … ROLLBACK`, so the
    /// server refuses any write whatever the classifier thought. The path
    /// every agent read and every capture reading takes.
    public func executeReadOnly(_ sql: String, on connectionID: UUID, role: SessionRole = .background, rowLimit: Int? = 500) async throws -> QueryRun {
        // `exclusive`: no other caller's statement (or ROLLBACK) can land
        // between BEGIN and ROLLBACK on the shared background session.
        let s = try await session(connectionID, role: role)
        return try await s.exclusive { s in
            _ = try await s.run("BEGIN TRANSACTION READ ONLY", rowLimit: nil)
            do {
                let run = try await s.run(sql, rowLimit: rowLimit)
                _ = try? await s.run("ROLLBACK", rowLimit: nil)
                return run
            } catch {
                _ = try? await s.run("ROLLBACK", rowLimit: nil)
                throw error
            }
        }
    }

    public func cancel(_ connectionID: UUID, role: SessionRole = .console) {
        guard let s = sessions[SessionKey(connectionID: connectionID, role: role)] else { return }
        Task { await s.cancel() }
    }

    // MARK: - Schema

    public func refreshSchema(_ connectionID: UUID) async {
        guard let config = connection(connectionID) else { return }
        do {
            let s = try await session(connectionID, role: .background)
            let snapshot = try await SchemaIntrospector.load(from: s, schemas: config.schemas)
            schemas[connectionID] = snapshot
            schemaErrors[connectionID] = nil
        } catch {
            schemaErrors[connectionID] = error.localizedDescription
        }
    }
}

/// Where the operator is inside one project's Databases item. In-memory,
/// one per project (`DatabaseExplorerStore.workspace(for:)`).
@MainActor
public final class DatabaseWorkspace: ObservableObject {
    public let projectID: UUID

    /// What the Databases pane shows.
    public enum Page: Hashable, Sendable {
        case console
        case table(connectionID: UUID, schema: String, name: String)
        case savedQueries
        case findings
    }

    @Published public var page: Page = .console
    @Published public var selectedConnectionID: UUID?
    @Published public var consoles: [ConsoleTab] = []
    @Published public var selectedConsoleID: UUID?
    /// Expanded tree nodes (`connection:<id>`, `schema:<id>:<name>`, …).
    @Published public var expanded: Set<String> = []
    @Published public var selectedSavedQueryID: String?
    @Published public var selectedInboxItemID: UUID?
    @Published public var selectedFindingID: String?
    /// The DB agent's terminal beside the page, and its width.
    @Published public var agentPanelOpen = false
    @Published public var agentPanelWidth: Double = 480

    public init(projectID: UUID) {
        self.projectID = projectID
    }
}

/// One console tab: its SQL, the connection it runs on, its last run.
public struct ConsoleTab: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var connectionID: UUID?
    public var sql: String
    /// The saved query it was opened from, if any.
    public var savedQueryID: String?
    /// Parameter values typed for this tab (`:name` → text; nil = NULL).
    public var parameterValues: [String: String?]

    public init(id: UUID = UUID(), title: String, connectionID: UUID?, sql: String = "", savedQueryID: String? = nil,
                parameterValues: [String: String?] = [:]) {
        self.id = id
        self.title = title
        self.connectionID = connectionID
        self.sql = sql
        self.savedQueryID = savedQueryID
        self.parameterValues = parameterValues
    }
}
