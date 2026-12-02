import Foundation

/// One open connection to a Postgres server. Statements run one at a time
/// (the protocol is sequential); `cancel` interrupts the running one from
/// another connection (Postgres's CancelRequest).
public protocol DatabaseSession: AnyObject, Sendable {
    /// `server_version` as reported at startup (`17.2`).
    var serverVersion: String { get }
    /// `server_version_num` (`170002`).
    var serverVersionNumber: Int { get }
    var isClosed: Bool { get }

    /// Runs a script (one or more statements) with the simple query
    /// protocol: text results, one `StatementResult` per statement.
    /// `rowLimit` keeps at most that many rows per statement and marks it
    /// `truncated`; the rest are read and dropped.
    /// When a statement fails it throws `ScriptFailure`: the server's error
    /// plus what the statements before it returned (an implicit
    /// transaction of a multi-statement script is rolled back by the
    /// server). Client-side failures throw `DatabaseClientError`.
    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun

    /// Runs `body` with the session to itself: no other caller's statement
    /// runs between the ones `body` sends through the session it is given
    /// (a transaction spanning several `run`s: dry runs, prepared
    /// statements). Calling `run` on the original session inside `body`
    /// waits forever.
    func exclusive<T: Sendable>(_ body: @Sendable (DatabaseSession) async throws -> T) async throws -> T

    /// Interrupts the statement running now, if any.
    func cancel() async

    func close() async
}

extension DatabaseSession {
    /// For sessions with nothing else to interleave (test fakes).
    public func exclusive<T: Sendable>(_ body: @Sendable (DatabaseSession) async throws -> T) async throws -> T {
        try await body(self)
    }
}

/// Opens sessions. The app uses `PostgresConnector`; tests use fakes.
public protocol DatabaseConnector: Sendable {
    /// `password` is already resolved (`DatabasePasswords`). An SSH tunnel,
    /// when the connection has one, is started and owned by the session.
    func connect(_ connection: DatabaseConnection, password: String?) async throws -> DatabaseSession
}
