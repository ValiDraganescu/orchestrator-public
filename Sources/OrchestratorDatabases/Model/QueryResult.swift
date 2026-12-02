import Foundation

/// One column of a result, from Postgres's RowDescription.
public struct ResultColumn: Hashable, Sendable, Codable {
    public var name: String
    /// The type's OID (`pg_type.oid`).
    public var typeOID: UInt32
    /// The type's name when known (`int8`, `text`, `invoice_status`, …).
    public var typeName: String?

    public init(name: String, typeOID: UInt32, typeName: String? = nil) {
        self.name = name
        self.typeOID = typeOID
        self.typeName = typeName
    }
}

/// A NOTICE / WARNING / INFO the server sent while a statement ran.
public struct ServerNotice: Hashable, Sendable, Codable {
    public var severity: String
    public var message: String
    public var detail: String?
    public var hint: String?

    public init(severity: String, message: String, detail: String? = nil, hint: String? = nil) {
        self.severity = severity
        self.message = message
        self.detail = detail
        self.hint = hint
    }
}

/// The outcome of one statement. A script of several statements gives one
/// `StatementResult` per statement, in order.
public struct StatementResult: Hashable, Sendable, Codable {
    public var columns: [ResultColumn]
    /// Text values as Postgres prints them; nil = SQL NULL.
    public var rows: [[String?]]
    /// `SELECT 5`, `UPDATE 3`, `CREATE INDEX`, …
    public var commandTag: String
    /// True when more rows came back than the row limit kept.
    public var truncated: Bool

    public init(columns: [ResultColumn] = [], rows: [[String?]] = [], commandTag: String = "", truncated: Bool = false) {
        self.columns = columns
        self.rows = rows
        self.commandTag = commandTag
        self.truncated = truncated
    }

    /// Rows affected / returned, parsed from the command tag (`UPDATE 3` → 3).
    public var affectedRows: Int? {
        guard let last = commandTag.split(separator: " ").last else { return nil }
        return Int(last)
    }
}

/// A script's run: its statements' results, the notices, timing.
public struct QueryRun: Sendable, Codable {
    public var statements: [StatementResult]
    public var notices: [ServerNotice]
    public var duration: TimeInterval
    public var startedAt: Date

    public init(statements: [StatementResult], notices: [ServerNotice] = [], duration: TimeInterval, startedAt: Date) {
        self.statements = statements
        self.notices = notices
        self.duration = duration
        self.startedAt = startedAt
    }
}

/// An error the server reported (ErrorResponse), with its SQLSTATE.
public struct DatabaseServerError: Error, LocalizedError, Hashable, Sendable, Codable {
    public var severity: String
    public var sqlState: String
    public var message: String
    public var detail: String?
    public var hint: String?
    /// 1-based character position in the statement, when the server gave one.
    public var position: Int?

    public init(severity: String, sqlState: String, message: String, detail: String? = nil, hint: String? = nil, position: Int? = nil) {
        self.severity = severity
        self.sqlState = sqlState
        self.message = message
        self.detail = detail
        self.hint = hint
        self.position = position
    }

    public var errorDescription: String? {
        var text = "\(severity): \(message) (\(sqlState))"
        if let detail { text += "\n\(detail)" }
        if let hint { text += "\nHint: \(hint)" }
        return text
    }
}

/// A script that stopped at a failing statement: the server's error, and
/// what ran before it.
public struct ScriptFailure: Error, LocalizedError, Sendable {
    public var error: DatabaseServerError
    public var partial: QueryRun

    public init(error: DatabaseServerError, partial: QueryRun) {
        self.error = error
        self.partial = partial
    }

    public var errorDescription: String? { error.errorDescription }
}

/// A client-side failure: could not connect, TLS refused, tunnel down,
/// protocol surprise, cancelled.
public struct DatabaseClientError: Error, LocalizedError, Hashable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
