import Foundation

/// The chat an Inbox item or a write request came from.
public struct AgentOrigin: Codable, Hashable, Sendable {
    /// The terminal's session id, when the caller identified itself.
    public var sessionID: UUID?
    /// The terminal's name as the operator sees it (`tax report`, `DB agent`).
    public var name: String
    /// The project the chat runs in, when it isn't the target project.
    public var projectName: String?

    public init(sessionID: UUID?, name: String, projectName: String? = nil) {
        self.sessionID = sessionID
        self.name = name
        self.projectName = projectName
    }
}

/// SQL an agent wrote for the operator to run by hand: the only way an
/// agent's change reaches a prod database. Lives in `databases.sqlite`
/// until the operator keeps it as a saved query, runs it, or discards it.
public struct InboxItem: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case open
        /// Turned into a saved query file.
        case kept
        case ran
        case discarded
    }

    public var id: UUID
    public var projectID: UUID
    /// The connection it is meant for; nil = the operator picks.
    public var connectionID: UUID?
    public var title: String
    public var sql: String
    /// The agent's explanation: what it does, what to check first.
    public var note: String?
    public var parameters: [QueryParameter]
    /// Classified when filed (`StatementClassifier`): true when any
    /// statement changes data or schema.
    public var isWrite: Bool
    public var origin: AgentOrigin
    public var status: Status
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), projectID: UUID, connectionID: UUID?, title: String, sql: String, note: String? = nil,
                parameters: [QueryParameter] = [], isWrite: Bool, origin: AgentOrigin, status: Status = .open,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.projectID = projectID
        self.connectionID = connectionID
        self.title = title
        self.sql = sql
        self.note = note
        self.parameters = parameters
        self.isWrite = isWrite
        self.origin = origin
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// What a write would do, found by running it in a transaction that is
/// rolled back.
public struct DryRunSummary: Codable, Hashable, Sendable {
    public struct Statement: Codable, Hashable, Sendable {
        public var commandTag: String
        public var affectedRows: Int?
        public init(commandTag: String, affectedRows: Int?) {
            self.commandTag = commandTag
            self.affectedRows = affectedRows
        }
    }

    public var statements: [Statement]
    /// A sample of rows a `RETURNING`-able statement touched (up to a few),
    /// when one could be taken.
    public var sample: StatementResult?
    public var notices: [ServerNotice]
    public var duration: TimeInterval
    /// Set when the dry run itself failed (the write would fail too).
    public var error: String?

    public init(statements: [Statement], sample: StatementResult? = nil, notices: [ServerNotice] = [], duration: TimeInterval, error: String? = nil) {
        self.statements = statements
        self.sample = sample
        self.notices = notices
        self.duration = duration
        self.error = error
    }
}

/// A write waiting for, or decided by, the operator: an agent's
/// `db_execute` on a non-prod connection, or the operator's own write from
/// the console on a connection whose writes ask each time.
public struct WriteApproval: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case pending
        case approved
        case denied
        /// Approved, but running it failed.
        case failed
        /// The agent stopped waiting, or the app quit before a decision.
        case expired
    }

    public var id: UUID
    public var projectID: UUID
    public var connectionID: UUID
    /// nil = the operator's own console write.
    public var origin: AgentOrigin?
    /// Why the agent wants it, in its words.
    public var reason: String?
    public var sql: String
    public var dryRun: DryRunSummary?
    public var status: Status
    /// The operator's note back to the agent.
    public var note: String?
    /// What happened when it ran (`UPDATE 1204 · 91 ms`) or why it failed.
    public var outcome: String?
    public var createdAt: Date
    public var decidedAt: Date?

    public init(id: UUID = UUID(), projectID: UUID, connectionID: UUID, origin: AgentOrigin?, reason: String?, sql: String,
                dryRun: DryRunSummary? = nil, status: Status = .pending, note: String? = nil, outcome: String? = nil,
                createdAt: Date = Date(), decidedAt: Date? = nil) {
        self.id = id
        self.projectID = projectID
        self.connectionID = connectionID
        self.origin = origin
        self.reason = reason
        self.sql = sql
        self.dryRun = dryRun
        self.status = status
        self.note = note
        self.outcome = outcome
        self.createdAt = createdAt
        self.decidedAt = decidedAt
    }
}

/// An approved write while it runs, and its result until the operator
/// closes it (`DatabaseExplorerStore.approvalRuns`): the approval sheet
/// shows the statement running, how far it got and the time, then what
/// happened. In memory only; the approval itself is persisted.
public struct ApprovalRun: Hashable, Sendable, Identifiable {
    public enum Phase: Hashable, Sendable {
        case running
        /// Cancel was sent; the statement stops and everything rolls back.
        case cancelling
        case finished(succeeded: Bool, outcome: String)
    }

    public var approval: WriteApproval
    public var startedAt: Date
    public var statementCount: Int
    /// Statements done so far.
    public var completed: Int
    /// The one running now (first line, trimmed).
    public var current: String?
    public var phase: Phase
    public var finishedAt: Date?

    public var id: UUID { approval.id }
    public var isFinished: Bool { if case .finished = phase { true } else { false } }

    public init(approval: WriteApproval, statementCount: Int, startedAt: Date = Date()) {
        self.approval = approval
        self.startedAt = startedAt
        self.statementCount = statementCount
        self.completed = 0
        self.phase = .running
    }
}
