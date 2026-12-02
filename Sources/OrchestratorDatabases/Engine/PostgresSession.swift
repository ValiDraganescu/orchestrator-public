import Foundation
import NIOCore
import os
import OrchestratorCore

/// What startup learned about the backend.
struct BackendInfo: Sendable {
    var serverVersion: String
    var processID: Int32?
    var secretKey: Int32?
    /// Where CancelRequest goes: the address we connected to (the tunnel's
    /// local end when there is one).
    var host: String
    var port: Int
}

/// One authenticated connection running the simple query protocol.
/// Statements run strictly one at a time (`gate`); `cancel` and `close`
/// never wait for it.
actor PostgresSession: DatabaseSession {
    nonisolated let serverVersion: String
    nonisolated var serverVersionNumber: Int { versionNumber.withLock { $0 } }
    nonisolated var isClosed: Bool { wire.closed.isSet }

    private nonisolated let wire: WireChannel
    private nonisolated let info: BackendInfo
    private nonisolated let versionNumber = OSAllocatedUnfairLock(initialState: 0)
    private let tunnel: SSHTunnelProcess?
    /// FIFO mutex over statements: actors are reentrant, so a run suspended
    /// on I/O would otherwise let the next one start.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// `pg_type.typname` per OID, beyond the built-in ones.
    private var typeNames: [UInt32: String] = [:]

    init(wire: WireChannel, info: BackendInfo, tunnel: SSHTunnelProcess?) {
        self.wire = wire
        self.info = info
        self.serverVersion = info.serverVersion
        self.tunnel = tunnel
    }

    /// Right after startup: the numeric version, and the read-only default
    /// when the connection's writes are off.
    func prepare(readOnly: Bool) async throws {
        let run = try await run("SHOW server_version_num", rowLimit: nil)
        let number = run.statements.first?.rows.first?.first.flatMap { $0 }.flatMap { Int($0) } ?? 0
        versionNumber.withLock { $0 = number }
        if readOnly { _ = try await self.run("SET default_transaction_read_only = on", rowLimit: nil) }
    }

    // MARK: - DatabaseSession

    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        await enterGate()
        defer { leaveGate() }
        return try await runHoldingGate(sql, rowLimit: rowLimit)
    }

    func exclusive<T: Sendable>(_ body: @Sendable (DatabaseSession) async throws -> T) async throws -> T {
        await enterGate()
        defer { leaveGate() }
        return try await body(ExclusiveSessionView(owner: self))
    }

    private func enterGate() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func leaveGate() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func cancel() async {
        guard let pid = info.processID, let key = info.secretKey, !isClosed else { return }
        do {
            let side = try await WireChannel.connect(host: info.host, port: info.port, timeout: .seconds(5))
            try? await side.send(FrontendMessage.cancelRequest(processID: pid, secretKey: key))
            // The server closes it once it has read the request.
            _ = try? await side.next()
            side.close()
        } catch {
            Log.info("databases: cancel request failed: \(error.localizedDescription)")
        }
    }

    func close() async {
        if !isClosed {
            try? await wire.send(FrontendMessage.terminate())
            wire.close()
        }
        tunnel?.stop()
    }

    // MARK: - Simple query

    fileprivate func runHoldingGate(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        var run = try await simpleQuery(sql, rowLimit: rowLimit)
        await nameTypes(in: &run)
        return run
    }

    /// One Query message through to ReadyForQuery.
    private func simpleQuery(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        guard !isClosed else { throw DatabaseClientError("The connection is closed.") }
        let startedAt = Date()
        let clock = ContinuousClock.now
        var statements: [StatementResult] = []
        var notices: [ServerNotice] = []
        var current: StatementResult?
        var failure: DatabaseServerError?
        var refusedCopyIn = false

        try await wire.send(FrontendMessage.query(sql))
        do {
            loop: while true {
                switch try await wire.next() {
                case .rowDescription(let fields):
                    current = StatementResult(columns: fields.map { ResultColumn(name: $0.name, typeOID: $0.typeOID) })
                case .dataRow(let row):
                    guard current != nil else { break }
                    if let rowLimit, current!.rows.count >= rowLimit {
                        current!.truncated = true
                    } else {
                        current!.rows.append(try BackendMessage.decodeDataRow(row))
                    }
                case .copyOutResponse:
                    current = StatementResult(columns: [ResultColumn(name: "copy", typeOID: 25, typeName: "text")])
                case .copyData(let data):
                    guard current != nil else { break }
                    if let rowLimit, current!.rows.count >= rowLimit {
                        current!.truncated = true
                    } else {
                        var line = String(decoding: data.readableBytesView, as: UTF8.self)
                        if line.hasSuffix("\n") { line.removeLast() }
                        current!.rows.append([line])
                    }
                case .copyInResponse:
                    // The console has no file to stream; the server answers
                    // CopyFail with an ErrorResponse.
                    refusedCopyIn = true
                    try await wire.send(FrontendMessage.copyFail("COPY FROM STDIN is not supported by the Orchestrator console"))
                case .copyBothResponse:
                    wire.close()
                    throw DatabaseClientError("Replication (COPY BOTH) is not supported.")
                case .commandComplete(let tag):
                    var done = current ?? StatementResult()
                    done.commandTag = tag
                    statements.append(done)
                    current = nil
                case .emptyQueryResponse:
                    current = nil
                case .notice(let fields):
                    notices.append(ServerNotice(fields: fields))
                case .error(let fields):
                    var error = DatabaseServerError(fields: fields)
                    if refusedCopyIn {
                        error.message = "COPY … FROM STDIN needs a client that streams a file; the console can't. Use \\copy in psql, or INSERT the rows."
                    }
                    failure = error
                    current = nil
                case .readyForQuery:
                    break loop
                case .authentication, .parameterStatus, .backendKeyData, .copyDone, .other:
                    break
                }
            }
        } catch let error as DatabaseClientError {
            // A FATAL error (terminated by an administrator, …) comes just
            // before the server hangs up: that is the better explanation.
            if let failure {
                throw ScriptFailure(error: failure, partial: QueryRun(statements: statements, notices: notices,
                                                                     duration: Self.seconds(since: clock), startedAt: startedAt))
            }
            throw error
        }
        let run = QueryRun(statements: statements, notices: notices, duration: Self.seconds(since: clock), startedAt: startedAt)
        if let failure { throw ScriptFailure(error: failure, partial: run) }
        return run
    }

    private static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    // MARK: - Type names

    /// Fills `typeName` on every column: built-ins from a table, the rest
    /// from `pg_type` once per session. Best effort (inside a failed
    /// transaction the lookup fails and the names stay nil).
    private func nameTypes(in run: inout QueryRun) async {
        let unknown = Set(run.statements.flatMap { $0.columns.map(\.typeOID) })
            .filter { BuiltinTypes.names[$0] == nil && typeNames[$0] == nil && $0 != 0 }
        if !unknown.isEmpty, !isClosed {
            let list = unknown.map(String.init).sorted().joined(separator: ",")
            if let lookup = try? await simpleQuery("SELECT oid::int8, typname FROM pg_catalog.pg_type WHERE oid IN (\(list))", rowLimit: nil) {
                for row in lookup.statements.first?.rows ?? [] {
                    if let oid = row[0].flatMap({ UInt32($0) }), let name = row[1] { typeNames[oid] = name }
                }
            }
        }
        for s in run.statements.indices {
            for c in run.statements[s].columns.indices where run.statements[s].columns[c].typeName == nil {
                let oid = run.statements[s].columns[c].typeOID
                run.statements[s].columns[c].typeName = BuiltinTypes.names[oid] ?? typeNames[oid]
            }
        }
    }
}

/// The session handed to `exclusive`'s body: runs without taking the gate,
/// which the body already holds.
private final class ExclusiveSessionView: DatabaseSession, @unchecked Sendable {
    let owner: PostgresSession
    init(owner: PostgresSession) { self.owner = owner }

    var serverVersion: String { owner.serverVersion }
    var serverVersionNumber: Int { owner.serverVersionNumber }
    var isClosed: Bool { owner.isClosed }

    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        try await owner.runHoldingGate(sql, rowLimit: rowLimit)
    }

    func exclusive<T: Sendable>(_ body: @Sendable (DatabaseSession) async throws -> T) async throws -> T {
        try await body(self)
    }

    func cancel() async { await owner.cancel() }
    func close() async { await owner.close() }
}

/// `typname` of the built-in types results usually carry, so most runs need
/// no `pg_type` lookup.
enum BuiltinTypes {
    static let names: [UInt32: String] = [
        16: "bool", 17: "bytea", 18: "char", 19: "name", 20: "int8", 21: "int2", 23: "int4", 24: "regproc", 25: "text",
        26: "oid", 28: "xid", 114: "json", 142: "xml", 194: "pg_node_tree", 199: "_json", 650: "cidr", 700: "float4",
        701: "float8", 705: "unknown", 790: "money", 829: "macaddr", 869: "inet", 1000: "_bool", 1001: "_bytea",
        1002: "_char", 1003: "_name", 1005: "_int2", 1007: "_int4", 1009: "_text", 1015: "_varchar", 1016: "_int8",
        1021: "_float4", 1022: "_float8", 1028: "_oid", 1033: "aclitem", 1034: "_aclitem", 1042: "bpchar",
        1043: "varchar", 1082: "date", 1083: "time", 1114: "timestamp", 1115: "_timestamp", 1182: "_date",
        1184: "timestamptz", 1185: "_timestamptz", 1186: "interval", 1231: "_numeric", 1266: "timetz", 1560: "bit",
        1562: "varbit", 1700: "numeric", 2205: "regclass", 2206: "regtype", 2249: "record", 2278: "void",
        2950: "uuid", 2951: "_uuid", 3220: "pg_lsn", 3614: "tsvector", 3615: "tsquery", 3802: "jsonb",
        3807: "_jsonb", 4089: "regnamespace", 5069: "xid8",
    ]
}
