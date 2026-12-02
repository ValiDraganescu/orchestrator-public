import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorDatabases

/// A session that records what it was sent and answers from a closure.
final class FakeDatabaseSession: DatabaseSession, @unchecked Sendable {
    let serverVersion: String
    let serverVersionNumber: Int
    var isClosed = false
    private let lock = NSLock()
    private var _sent: [String] = []
    var answer: (String) throws -> [StatementResult]

    init(versionNumber: Int = 170002, answer: @escaping (String) throws -> [StatementResult] = { _ in [StatementResult(commandTag: "SELECT 0")] }) {
        serverVersion = "\(versionNumber / 10000).\(versionNumber % 100)"
        serverVersionNumber = versionNumber
        self.answer = answer
    }

    var sent: [String] {
        lock.lock(); defer { lock.unlock() }
        return _sent
    }

    func run(_ sql: String, rowLimit: Int?) async throws -> QueryRun {
        lock.lock(); _sent.append(sql); lock.unlock()
        return QueryRun(statements: try answer(sql), duration: 0.012, startedAt: Date())
    }

    func cancel() async {}
    func close() async { isClosed = true }
}

struct FakeConnector: DatabaseConnector {
    let session: FakeDatabaseSession
    func connect(_ connection: DatabaseConnection, password: String?) async throws -> DatabaseSession { session }
}

@MainActor
final class DatabaseControlHandlersTests: XCTestCase {
    var dir: URL!
    var session: FakeDatabaseSession!
    var store: DatabaseExplorerStore!
    var handlers: DatabaseCommandHandlers!
    let projectA = UUID()
    let projectB = UUID()
    let caller = UUID()

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("b"), withIntermediateDirectories: true)
        session = FakeDatabaseSession()
        let repository = try DatabasesRepository(at: dir.appendingPathComponent("databases.sqlite"))
        store = DatabaseExplorerStore(repository: repository, connector: FakeConnector(session: session))
        let names = [projectA: "app", projectB: "billing"]
        let roots = [projectA: dir.appendingPathComponent("a").path, projectB: dir.appendingPathComponent("b").path]
        store.projectRoot = { roots[$0] }
        store.projectName = { names[$0] }
        let caller = self.caller
        handlers = DatabaseControlHandlers.make(store: store, hooks: DatabaseHandlerHooks(
            callerName: { $0 == caller ? "tax report" : nil },
            findProject: { text in names.first { $0.value.caseInsensitiveCompare(text) == .orderedSame || $0.key.uuidString == text }?.key },
            projectNames: { Array(names.values) }
        ))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func add(_ name: String, _ env: DatabaseEnvironment, access: AgentAccess, project: UUID? = nil, writes: WritePolicy? = nil) -> DatabaseConnection {
        let c = DatabaseConnection(projectID: project ?? projectA, name: name, environment: env, database: "app", user: "me",
                                   passwordSource: .none, writes: writes, agentAccess: access)
        store.save(c)
        return c
    }

    func call(_ cmd: String, _ args: [String: Any] = [:], project: UUID? = nil) async throws -> [String: Any] {
        let req = Request(cmd: cmd, args: args.mapValues { AnyCodable($0) })
        let result = try await handlers.handle(req, CommandContext(projectID: project ?? projectA, sessionID: caller))
        return result?.value as? [String: Any] ?? [:]
    }

    func refusal(_ cmd: String, _ args: [String: Any] = [:]) async -> String {
        do {
            _ = try await call(cmd, args)
            XCTFail("\(cmd) was not refused")
            return ""
        } catch let e as CommandError {
            return e.message
        } catch {
            XCTFail("unexpected \(error)")
            return ""
        }
    }

    // MARK: Refusals

    func testAccessOffRefusesEveryCommandNamingTheConnection() async {
        add("Local", .local, access: .off)
        for cmd in ["db_query", "db_schema", "db_explain", "db_execute", "db_shape"] {
            let msg = await refusal(cmd, ["connection": "Local", "sql": "select 1", "reason": "x"])
            XCTAssertTrue(msg.contains("agent access is off"), "\(cmd): \(msg)")
        }
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testProdExecuteIsRefusedTowardsTheInbox() async {
        add("Prod", .prod, access: .readWrite, writes: .askEachTime)
        let msg = await refusal("db_execute", ["connection": "Prod", "sql": "delete from t", "reason": "cleanup"])
        XCTAssertTrue(msg.contains("prod"), msg)
        XCTAssertTrue(msg.contains("db_inbox_add"), msg)
        XCTAssertTrue(store.pendingApprovals[projectA, default: []].isEmpty)
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testExecuteNeedsReadWriteAccess() async {
        add("Local", .local, access: .read)
        let msg = await refusal("db_execute", ["sql": "delete from t", "reason": "cleanup"])
        XCTAssertTrue(msg.contains("db_execute isn't allowed"), msg)
    }

    func testWriteThroughQueryIsRefusedBeforeTheServer() async {
        add("Local", .local, access: .read)
        let msg = await refusal("db_query", ["sql": "select 1; update t set a = 1"])
        XCTAssertTrue(msg.contains("db_inbox_add"), msg)
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testSeveralConnectionsNeedAName() async {
        add("Local", .local, access: .read)
        add("Staging", .staging, access: .read)
        let msg = await refusal("db_query", ["sql": "select 1"])
        XCTAssertTrue(msg.contains("connection required"), msg)
    }

    // MARK: Adding connections

    func testAnAgentAddsAConnectionThatWaitsForTheOperatorsAuthentication() async throws {
        let out = try await call("db_connection_add", [
            "name": "staging", "environment": "staging",
            "host": "app-staging-db.abc.eu-north-1.rds.amazonaws.com", "database": "app", "user": "admin", "ssl_mode": "require",
            "ssh_tunnel": ["host": "13.62.101.66", "user": "ec2-user", "identity_file": "~/.ssh/bastion.pem"],
        ])
        XCTAssertEqual(out["awaiting_authentication"] as? Bool, true)
        XCTAssertEqual(out["added_by"] as? String, "tax report")
        let conn = try XCTUnwrap(store.connections(of: projectA).first)
        XCTAssertEqual(conn.awaitingAuthentication?.name, "tax report")
        XCTAssertEqual(conn.passwordSource, PasswordSource.none)
        XCTAssertEqual(conn.port, 5432)
        XCTAssertEqual(conn.sslMode, .require)
        XCTAssertEqual(conn.writes, .askEachTime)
        XCTAssertEqual(conn.agentAccess, .read)
        XCTAssertEqual(conn.sshTunnel?.host, "13.62.101.66")
        XCTAssertEqual(conn.sshTunnel?.port, 22)
        XCTAssertEqual(conn.sshTunnel?.identityFile, NSHomeDirectory() + "/.ssh/bastion.pem")

        // Nothing goes through it until the operator sets up authentication.
        for cmd in ["db_query", "db_schema", "db_explain", "db_shape"] {
            let msg = await refusal(cmd, ["connection": "staging", "sql": "select 1"])
            XCTAssertTrue(msg.contains("waits for the operator"), "\(cmd): \(msg)")
        }
        do {
            _ = try await store.session(conn.id)
            XCTFail("connected without authentication")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("waits for its authentication"), error.localizedDescription)
        }
        XCTAssertTrue(session.sent.isEmpty)

        // The operator saves it from the sheet: the connection works.
        var setUp = conn
        setUp.passwordSource = .keychain
        setUp.awaitingAuthentication = nil
        store.save(setUp)
        _ = try await call("db_query", ["connection": "staging", "sql": "select 1"])
        XCTAssertFalse(session.sent.isEmpty)
    }

    func testAddingAConnectionRefusesCredentialsAndDuplicates() async {
        let base: [String: Any] = ["name": "prod", "environment": "prod", "host": "db", "database": "app", "user": "admin"]
        for key in ["password", "url", "DATABASE_URL"] {
            let msg = await refusal("db_connection_add", base.merging([key: "postgres://admin:secret@db/app"]) { a, _ in a })
            XCTAssertTrue(msg.contains("never pass credentials"), "\(key): \(msg)")
        }
        XCTAssertTrue(store.connections(of: projectA).isEmpty, "nothing stored")
        let keyMsg = await refusal("db_connection_add", base.merging(["ssh_tunnel": ["host": "b", "identity_file": "-----BEGIN OPENSSH PRIVATE KEY-----"]]) { a, _ in a })
        XCTAssertTrue(keyMsg.contains("never the key itself"), keyMsg)

        _ = try? await call("db_connection_add", base)
        let prod = store.connections(of: projectA).first
        XCTAssertEqual(prod?.writes, .readOnly, "prod starts read-only")
        XCTAssertEqual(prod?.agentAccess, .read)
        let dup = await refusal("db_connection_add", base.merging(["name": "PROD"]) { _, b in b })
        XCTAssertTrue(dup.contains("already has a connection"), dup)
    }

    func testAnotherProjectsChatCanAddAConnectionThere() async throws {
        let out = try await call("db_connection_add", ["project": "billing", "name": "local", "environment": "local",
                                                       "host": "localhost", "database": "billing", "user": "postgres"])
        XCTAssertEqual(out["project"] as? String, "billing")
        XCTAssertEqual(store.connections(of: projectB).first?.awaitingAuthentication?.projectName, "app")
        XCTAssertTrue(store.connections(of: projectA).isEmpty)
    }

    // MARK: Reads

    func testQueryRunsInsideAReadOnlyTransaction() async throws {
        add("Local", .local, access: .read)
        session.answer = { sql in
            sql.hasPrefix("select") ? [StatementResult(columns: [ResultColumn(name: "n", typeOID: 23, typeName: "int4")], rows: [["1"], [nil]],
                                                       commandTag: "SELECT 2")] : []
        }
        let out = try await call("db_query", ["sql": "select n from t", "limit": 5000])
        XCTAssertEqual(session.sent, ["BEGIN TRANSACTION READ ONLY", "select n from t", "ROLLBACK"])
        XCTAssertEqual(out["row_limit"] as? Int, DatabaseControlHandlers.maxRowLimit)
        let statement = (out["statements"] as? [[String: Any]])?.first
        XCTAssertEqual(statement?["row_count"] as? Int, 2)
        XCTAssertTrue((statement?["rows"] as? [[Any]])?[1][0] is NSNull)
    }

    func testExplainWithParametersUsesAGenericPlan() async throws {
        add("Local", .local, access: .read)
        session.answer = { sql in sql.hasPrefix("EXPLAIN") ? [StatementResult(rows: [["Seq Scan on t"]], commandTag: "EXPLAIN")] : [] }
        let out = try await call("db_explain", ["sql": "select * from t where id = :id"])
        XCTAssertTrue(session.sent.contains("EXPLAIN (FORMAT TEXT, GENERIC_PLAN) select * from t where id = $1"), "\(session.sent)")
        XCTAssertEqual(out["plan"] as? String, "Seq Scan on t")
        let msg = await refusal("db_explain", ["sql": "delete from t", "analyze": true])
        XCTAssertTrue(msg.contains("writes"), msg)
    }

    // MARK: Proposals

    func testInboxFromAnotherProjectRecordsTheChat() async throws {
        add("Billing prod", .prod, access: .read, project: projectB)
        let out = try await call("db_inbox_add", ["project": "billing", "connection": "Billing prod", "title": "Close stale invoices",
                                                  "sql": "update invoices set status = 'void' where id = :id", "note": "check count first"])
        XCTAssertEqual(out["is_write"] as? Bool, true)
        let item = try XCTUnwrap(store.inbox[projectB]?.first)
        XCTAssertEqual(item.origin.name, "tax report")
        XCTAssertEqual(item.origin.projectName, "app")
        XCTAssertEqual(item.origin.sessionID, caller)
        XCTAssertEqual(item.parameters.map(\.name), ["id"])
        XCTAssertEqual(try store.repository?.inbox(projectID: projectB).count, 1)
        XCTAssertTrue(session.sent.isEmpty, "the Inbox never runs anything")
    }

    func testInboxInOwnProjectHasNoProjectLabel() async throws {
        _ = try await call("db_inbox_add", ["title": "t", "sql": "select 1"])
        XCTAssertNil(store.inbox[projectA]?.first?.origin.projectName)
    }

    func testSavedQueryRoundTripKeepsVersions() async throws {
        let first = try await call("db_saved_save", ["project": "billing", "name": "Customer invoices", "folder": "Support",
                                                     "description": "Open invoices.", "sql": "select * from invoices where customer_id = :customer_id"])
        XCTAssertEqual(first["id"] as? String, "support/customer-invoices")
        let file = dir.appendingPathComponent("b/.orchestrator/queries/support/customer-invoices.sql")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("-- @name Customer invoices\n-- @folder Support\n"), text)
        XCTAssertTrue(text.contains("-- @author agent tax report (app)"), text)
        XCTAssertTrue(text.contains("-- @param customer_id"), text)

        _ = try await call("db_saved_save", ["project": "billing", "id": "support/customer-invoices", "name": "Customer invoices",
                                             "sql": "select * from invoices where customer_id = :customer_id order by 1"])
        let versions = store.versions(of: "support/customer-invoices", projectID: projectB)
        XCTAssertEqual(versions.count, 1)
        XCTAssertEqual(versions.first?.fileText, text)
        XCTAssertEqual(versions.first?.author, .agent(name: "tax report", project: "app"))

        let got = try await call("db_saved_get", ["project": "billing", "id": "Customer invoices"])
        XCTAssertEqual(got["sql"] as? String, "select * from invoices where customer_id = :customer_id order by 1")
        XCTAssertEqual(got["folder"] as? String, "Support", "an update without folder keeps it")
        XCTAssertEqual(got["description"] as? String, "Open invoices.")

        try store.restore(try XCTUnwrap(versions.first))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        XCTAssertEqual(store.versions(of: "support/customer-invoices", projectID: projectB).count, 2, "a restore is undoable")

        _ = try await call("db_saved_delete", ["project": "billing", "id": "support/customer-invoices"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.versions(of: "support/customer-invoices", projectID: projectB).count, 3)
        XCTAssertTrue(store.savedQueries[projectB, default: []].isEmpty)
    }

    func testSavedRunBindsLiteralsAndRefusesWrites() async throws {
        add("Local", .local, access: .read)
        try store.saveQuery(SavedQuery(id: "", name: "By id", sql: "select * from t where id = :id and note = :note -- :not_a_param"),
                            projectID: projectA, author: .user)
        let out = try await call("db_saved_run", ["id": "by-id", "values": ["id": "it's", "note": NSNull()]])
        XCTAssertEqual(out["sent"] as? String, "select * from t where id = 'it''s' and note = NULL -- :not_a_param")
        XCTAssertEqual(session.sent.dropFirst().first, out["sent"] as? String)

        let missing = await refusal("db_saved_run", ["id": "by-id", "values": ["id": "1"]])
        XCTAssertTrue(missing.contains(":note"), missing)

        try store.saveQuery(SavedQuery(id: "", name: "Purge", sql: "delete from t"), projectID: projectA, author: .user)
        let msg = await refusal("db_saved_run", ["id": "purge"])
        XCTAssertTrue(msg.contains("operator runs"), msg)
    }

    func testConsoleInsertOpensATabWithoutRunning() async throws {
        let c = add("Local", .local, access: .read)
        let out = try await call("db_console_insert", ["sql": "select 42"])
        let ws = store.workspace(for: projectA)
        XCTAssertEqual(ws.consoles.count, 1)
        XCTAssertEqual(ws.consoles.first?.id.uuidString, out["console_id"] as? String)
        XCTAssertEqual(ws.consoles.first?.connectionID, c.id)
        XCTAssertEqual(ws.consoles.first?.title, "From tax report")
        XCTAssertEqual(ws.selectedConsoleID, ws.consoles.first?.id)
        XCTAssertEqual(ws.page, .console)
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testConnectionsNeverCarryAPassword() async throws {
        add("Local", .local, access: .readWrite)
        let out = try await call("db_connections")
        let c = try XCTUnwrap((out["connections"] as? [[String: Any]])?.first)
        XCTAssertNil(c["password"])
        XCTAssertEqual(out["default"] as? String, "Local")
        XCTAssertEqual(c["agent_access"] as? String, "read_write")
        XCTAssertTrue((c["you_may"] as? String)?.contains("db_execute") ?? false)
    }

    // MARK: Approvals

    func testApprovedExecuteRunsInOneTransaction() async throws {
        add("Local", .local, access: .readWrite)
        session.answer = { sql in sql.hasPrefix("update") ? [StatementResult(commandTag: "UPDATE 3")] : [] }
        let pending = Task { try await self.call("db_execute", ["sql": "update t set a = 1", "reason": "fix the flag"]) }
        let approval = try await waitForPending()
        XCTAssertEqual(approval.origin?.name, "tax report")
        XCTAssertEqual(approval.reason, "fix the flag")
        XCTAssertEqual(try store.repository?.approval(approval.id)?.status, .pending)

        store.decide(approval.id, approve: true, note: "ok, once")
        let out = try await pending.value
        XCTAssertEqual(out["status"] as? String, "approved")
        XCTAssertEqual(out["operator_note"] as? String, "ok, once")
        XCTAssertTrue((out["outcome"] as? String)?.hasPrefix("UPDATE 3 · ") ?? false, "\(out)")
        XCTAssertEqual(Array(session.sent.suffix(3)), ["BEGIN", "update t set a = 1", "COMMIT"])
        XCTAssertEqual(try store.repository?.approval(approval.id)?.status, .approved)
        XCTAssertTrue(store.pendingApprovals[projectA, default: []].isEmpty)
    }

    func testApprovedScriptWithItsOwnBeginCommitRunsInOneTransactionWithProgress() async throws {
        add("Local", .local, access: .readWrite)
        let sql = "BEGIN;\nupdate t set a = 1;\nupdate u set b = 2;\nCOMMIT;"
        let pending = Task { try await self.call("db_execute", ["sql": sql, "reason": "r"]) }
        let approval = try await waitForPending()
        XCTAssertNil(approval.dryRun?.error, "the dry run unwraps the script's own BEGIN … COMMIT")
        store.decide(approval.id, approve: true, note: nil)
        XCTAssertEqual(store.approvalRuns[projectA]?.first?.statementCount, 2)
        let out = try await pending.value
        XCTAssertEqual(out["status"] as? String, "approved")
        XCTAssertEqual(Array(session.sent.suffix(4)), ["BEGIN", "update t set a = 1", "update u set b = 2", "COMMIT"])
        let run = try XCTUnwrap(store.approvalRun(approval.id))
        guard case .finished(true, _) = run.phase else { return XCTFail("\(run.phase)") }
        XCTAssertEqual(run.completed, 2)
        store.dismissApprovalRun(approval.id)
        XCTAssertNil(store.approvalRun(approval.id))
    }

    func testFailingApprovedWriteRollsBack() async throws {
        add("Local", .local, access: .readWrite)
        session.answer = { sql in
            if sql.hasPrefix("update") {
                throw ScriptFailure(error: DatabaseServerError(severity: "ERROR", sqlState: "23505", message: "duplicate key"),
                                    partial: QueryRun(statements: [], duration: 0, startedAt: Date()))
            }
            return []
        }
        let pending = Task { try await self.call("db_execute", ["sql": "update t set a = 1", "reason": "r"]) }
        let approval = try await waitForPending()
        store.decide(approval.id, approve: true, note: nil)
        let out = try await pending.value
        XCTAssertEqual(out["status"] as? String, "failed")
        XCTAssertEqual(session.sent.last, "ROLLBACK")
    }

    func testDeniedExecuteRunsNothing() async throws {
        add("Local", .local, access: .readWrite)
        let pending = Task { try await self.call("db_execute", ["sql": "delete from t", "reason": "r"]) }
        let approval = try await waitForPending()
        store.decide(approval.id, approve: false, note: "not today")
        let out = try await pending.value
        XCTAssertEqual(out["status"] as? String, "denied")
        XCTAssertTrue((out["message"] as? String)?.contains("not today") ?? false)
        // The dry run sends it inside BEGIN … ROLLBACK; nothing is ever committed.
        XCTAssertFalse(session.sent.contains("COMMIT"))
        XCTAssertEqual(session.sent.last, "ROLLBACK")
    }

    func testApprovalTimeoutExpires() async throws {
        let c = add("Local", .local, access: .readWrite)
        let result = await store.requestApproval(connectionID: c.id, sql: "delete from t", reason: "r", origin: nil, timeout: 0.05)
        XCTAssertEqual(result.status, .expired)
        XCTAssertEqual(try store.repository?.approval(result.id)?.status, .expired)
        XCTAssertTrue(store.pendingApprovals[projectA, default: []].isEmpty)
        // A late decision changes nothing.
        store.decide(result.id, approve: true, note: nil)
        XCTAssertEqual(try store.repository?.approval(result.id)?.status, .expired)
    }

    func testKeepInboxItemWritesASavedQuery() async throws {
        _ = try await call("db_inbox_add", ["title": "Late orders", "sql": "select * from orders where due < :day", "note": "weekly"])
        let item = try XCTUnwrap(store.inbox[projectA]?.first)
        let saved = try store.keepInboxItem(item.id, folder: nil)
        XCTAssertEqual(saved.id, "inbox/late-orders")
        XCTAssertEqual(saved.description, "weekly")
        XCTAssertTrue(store.inbox[projectA, default: []].isEmpty)
        XCTAssertEqual(try store.repository?.inboxItem(item.id)?.status, .kept)
        XCTAssertEqual(store.savedQueries[projectA]?.first?.author, .agent(name: "tax report", project: nil))
    }

    private func waitForPending(file: StaticString = #filePath, line: UInt = #line) async throws -> WriteApproval {
        for _ in 0..<200 {
            if let a = store.pendingApprovals[projectA]?.first { return a }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("no pending approval", file: file, line: line)
        throw CommandError("timeout")
    }
}
