import Foundation
import OrchestratorDatabases

/// One line of a run's Messages tab.
struct ConsoleMessage: Identifiable, Hashable {
    enum Level { case info, notice, success, error }
    let id = UUID()
    var date = Date()
    var level: Level
    var text: String
}

/// Which tab of the results is showing.
enum ResultsTab: Hashable {
    /// A statement's rows, by its index in the run.
    case result(Int)
    case messages
    case history
}

/// The run state of one console tab (or saved query / Inbox item): the
/// last outcome, its messages, the results tab, the row limit, and the
/// write guard every run goes through.
@MainActor
final class ConsoleRunModel: ObservableObject {
    @Published private(set) var isRunning = false
    /// Waiting for the operator's answer in the approval sheet.
    @Published private(set) var awaitingApproval = false
    @Published private(set) var outcome: ConsoleRunOutcome?
    @Published private(set) var connectionID: UUID?
    @Published private(set) var messages: [ConsoleMessage] = []
    @Published var tab: ResultsTab = .messages
    @Published var showJSON = false
    @Published var rowLimit = 500
    @Published var history: [DatabasesRepository.HistoryEntry] = []
    /// Server types of the SQL's parameters (`describeParameters`), by name.
    @Published var parameterTypes: [String: String] = [:]
    /// Bumped on every finished run: the grid's identity.
    @Published private(set) var runNumber = 0

    static let rowLimits = [100, 500, 1000, 5000]

    private var task: Task<Void, Never>?

    /// Runs SQL with the write guard: a write on a read-only connection goes
    /// to the server anyway (it refuses, and the error shows); on an
    /// ask-each-time connection it is dry-run and waits for approval (the
    /// page's approval sheet). Returns whether it ran to the end.
    @discardableResult
    func run(_ sql: String, parameters: [String: String?], connection: DatabaseConnection, store: DatabaseExplorerStore) async -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        connectionID = connection.id
        defer {
            isRunning = false
            awaitingApproval = false
            runNumber += 1
        }
        let used = parameters.filter { SQLScript.parameters(sql).contains($0.key) }

        if !SQLScript.isReadOnly(sql), connection.writes == .askEachTime {
            let bound = used.isEmpty ? sql : SQLBinding.bind(sql, values: used)
            append(.info, "A write: dry run first, then it waits for you to approve it.")
            awaitingApproval = true
            tab = .messages
            let approval = await store.requestApproval(connectionID: connection.id, sql: bound, reason: nil, origin: nil)
            awaitingApproval = false
            outcome = nil
            switch approval.status {
            case .approved:
                append(.success, "Ran in one transaction · \(approval.outcome ?? "done")")
                loadHistory(store: store, projectID: connection.projectID)
                return true
            case .denied:
                append(.info, "Denied; nothing ran." + (approval.note.map { " Note: \($0)" } ?? ""))
            case .failed:
                append(.error, approval.outcome ?? "It failed; nothing was written.")
            case .expired:
                append(.info, approval.outcome ?? "No decision; nothing ran.")
            case .pending:
                append(.info, "Still pending.")
            }
            return false
        }

        do {
            let out = try await store.runConsole(sql, parameters: used, on: connection.id, rowLimit: rowLimit)
            outcome = out
            report(out)
            loadHistory(store: store, projectID: connection.projectID)
            return true
        } catch let failure as ScriptFailure {
            outcome = ConsoleRunOutcome(sentText: sql, run: failure.partial)
            report(outcome!)
            append(.error, failure.error.errorDescription ?? failure.localizedDescription)
            tab = .messages
        } catch {
            append(.error, error.localizedDescription)
            tab = .messages
        }
        loadHistory(store: store, projectID: connection.projectID)
        return false
    }

    /// Starts `run` in a task the Cancel button can see finish.
    func start(_ sql: String, parameters: [String: String?], connection: DatabaseConnection, store: DatabaseExplorerStore,
               onSuccess: (() -> Void)? = nil) {
        guard !isRunning else { return }
        task = Task { [weak self] in
            guard let self else { return }
            if await self.run(sql, parameters: parameters, connection: connection, store: store) { onSuccess?() }
        }
    }

    func cancel(store: DatabaseExplorerStore) {
        guard isRunning, !awaitingApproval, let id = connectionID else { return }
        store.cancel(id)
        append(.info, "Cancel sent.")
    }

    func cancelTask() { task?.cancel() }

    func loadHistory(store: DatabaseExplorerStore, projectID: UUID) {
        guard let id = connectionID else { return }
        history = (try? store.repository?.history(projectID: projectID, connectionID: id)) ?? []
    }

    func showHistory(for connectionID: UUID, store: DatabaseExplorerStore, projectID: UUID) {
        self.connectionID = self.connectionID ?? connectionID
        loadHistory(store: store, projectID: projectID)
    }

    func clearMessages() { messages = [] }

    private func report(_ out: ConsoleRunOutcome) {
        append(.info, "Sent: \(out.sentText)")
        for (i, st) in out.run.statements.enumerated() {
            var line = "Statement \(i + 1): \(st.commandTag.isEmpty ? "done" : st.commandTag)"
            if st.truncated { line += " · showing the first \(st.rows.count) rows" }
            append(.success, line)
        }
        for n in out.run.notices {
            var line = "\(n.severity): \(n.message)"
            if let d = n.detail { line += " — \(d)" }
            if let h = n.hint { line += " (hint: \(h))" }
            append(.notice, line)
        }
        append(.info, "\(DatabasesStyle.duration(out.run.duration)) total")
        if let first = out.run.statements.indices.last(where: { !out.run.statements[$0].columns.isEmpty }) {
            tab = .result(first)
        } else {
            tab = .messages
        }
    }

    private func append(_ level: ConsoleMessage.Level, _ text: String) {
        messages.append(ConsoleMessage(level: level, text: text))
        if messages.count > 500 { messages.removeFirst(messages.count - 500) }
    }
}
