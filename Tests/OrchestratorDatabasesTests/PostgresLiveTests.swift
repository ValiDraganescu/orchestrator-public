import XCTest
@testable import OrchestratorDatabases

/// The live Postgres suite: runs against the throwaway server from
/// `scripts/dbx-test-postgres.sh start` and is skipped unless
/// `DBX_TEST_PORT` is set. Fixtures live in the `dbx_engine` schema,
/// rebuilt by the tests that need it.
final class PostgresLiveTests: XCTestCase {
    private static let env = ProcessInfo.processInfo.environment
    private let projectID = UUID()

    private func connection(user: String = "postgres", password: PasswordSource = .none, ssl: SSLMode = .disable,
                            writes: WritePolicy = .askEachTime) throws -> DatabaseConnection {
        guard let port = Self.env["DBX_TEST_PORT"].flatMap(Int.init) else {
            throw XCTSkip("DBX_TEST_PORT not set (scripts/dbx-test-postgres.sh start)")
        }
        return DatabaseConnection(projectID: projectID, name: "test-\(user)", host: Self.env["DBX_TEST_HOST"] ?? "127.0.0.1", port: port,
                                  database: Self.env["DBX_TEST_DB"] ?? "dbx_test", user: user, passwordSource: password,
                                  sslMode: ssl, writes: writes)
    }

    private func connect(user: String = "postgres", password: String? = nil, ssl: SSLMode = .disable,
                         writes: WritePolicy = .askEachTime) async throws -> DatabaseSession {
        try await PostgresConnector().connect(try connection(user: user, ssl: ssl, writes: writes), password: password)
    }

    private func fixture(_ s: DatabaseSession) async throws {
        _ = try await s.run("""
        DROP SCHEMA IF EXISTS dbx_engine CASCADE;
        CREATE SCHEMA dbx_engine;
        CREATE TYPE dbx_engine.mood AS ENUM ('happy', 'sad', 'meh');
        CREATE DOMAIN dbx_engine.positive AS int CHECK (VALUE > 0);
        CREATE TYPE dbx_engine.pair AS (a int, b text);
        CREATE TABLE dbx_engine.parents (id serial PRIMARY KEY, name text NOT NULL);
        COMMENT ON TABLE dbx_engine.parents IS 'the parents';
        CREATE TABLE dbx_engine.items (
            id uuid PRIMARY KEY,
            parent_id int REFERENCES dbx_engine.parents (id) ON DELETE CASCADE,
            mood dbx_engine.mood NOT NULL DEFAULT 'meh',
            created_at timestamptz NOT NULL DEFAULT now(),
            qty dbx_engine.positive
        );
        CREATE INDEX items_created_idx ON dbx_engine.items (created_at);
        CREATE VIEW dbx_engine.happy_items AS SELECT * FROM dbx_engine.items WHERE mood = 'happy';
        CREATE FUNCTION dbx_engine.double_it(x int) RETURNS int LANGUAGE sql AS $$ SELECT x * 2 $$;
        CREATE SEQUENCE dbx_engine.tickets;
        INSERT INTO dbx_engine.parents (name) VALUES ('p1');
        INSERT INTO dbx_engine.items (id, parent_id, mood, created_at) VALUES
            ('00000000-0000-0000-0000-000000000001', 1, 'happy', '2024-01-01T00:00:00Z'),
            ('00000000-0000-0000-0000-000000000002', 1, 'sad', '2024-02-01T00:00:00Z'),
            ('00000000-0000-0000-0000-000000000003', 1, 'happy', '2024-03-01T00:00:00Z');
        """, rowLimit: nil)
    }

    // MARK: - Auth + TLS

    func testTrustMD5AndSCRAMAuth() async throws {
        let trust = try await connect()
        XCTAssertFalse(trust.serverVersion.isEmpty)
        XCTAssertGreaterThanOrEqual(trust.serverVersionNumber, 110_000)
        await trust.close()
        XCTAssertTrue(trust.isClosed)

        let md5 = try await connect(user: "md5user", password: "md5-secret")
        let who = try await md5.run("SELECT current_user", rowLimit: nil)
        XCTAssertEqual(who.statements.first?.rows, [["md5user"]])
        await md5.close()

        let scram = try await connect(user: "scramuser", password: "scram-secret")
        let app = try await scram.run("SELECT current_user, current_setting('application_name')", rowLimit: nil)
        XCTAssertEqual(app.statements.first?.rows, [["scramuser", "Orchestrator"]])
        await scram.close()
    }

    func testWrongPasswordIsTheServersError() async throws {
        do {
            _ = try await connect(user: "scramuser", password: "nope")
            XCTFail("connected with a wrong password")
        } catch let error as DatabaseServerError {
            XCTAssertEqual(error.sqlState, "28P01")
            XCTAssertTrue(error.message.contains("password authentication failed"), error.message)
        }
        do {
            _ = try await connect(user: "md5user", password: "nope")
            XCTFail("connected with a wrong password")
        } catch let error as DatabaseServerError {
            XCTAssertEqual(error.sqlState, "28P01")
        }
        do {
            _ = try await connect(user: "scramuser", password: nil)
            XCTFail("connected without a password")
        } catch let error as DatabaseClientError {
            XCTAssertTrue(error.message.contains("password"), error.message)
        }
    }

    func testTLSModes() async throws {
        let sslQuery = "SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()"
        for mode in [SSLMode.require, .prefer] {
            let s = try await connect(user: "scramuser", password: "scram-secret", ssl: mode)
            let run = try await s.run(sslQuery, rowLimit: nil)
            XCTAssertEqual(run.statements.first?.rows, [["t"]], "\(mode)")
            await s.close()
        }
        let plain = try await connect(ssl: .disable)
        let value106 = try await plain.run(sslQuery, rowLimit: nil).statements.first?.rows
        XCTAssertEqual(value106, [["f"]])
        await plain.close()
        // The test server's certificate is self-signed: verification fails.
        do {
            _ = try await connect(ssl: .verifyFull)
            XCTFail("verify-full accepted a self-signed certificate")
        } catch let error as DatabaseClientError {
            XCTAssertTrue(error.message.contains("TLS"), error.message)
        }
    }

    // MARK: - Simple query

    func testMultiStatementScriptWithMixedResults() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let run = try await s.run("""
        CREATE TEMP TABLE mixed (a int);
        INSERT INTO mixed VALUES (1), (2);
        SELECT a FROM mixed ORDER BY a;
        ;
        UPDATE mixed SET a = a + 1;
        SELECT 'x' AS s
        """, rowLimit: nil)
        XCTAssertEqual(run.statements.map(\.commandTag), ["CREATE TABLE", "INSERT 0 2", "SELECT 2", "UPDATE 2", "SELECT 1"])
        XCTAssertEqual(run.statements[2].rows, [["1"], ["2"]])
        XCTAssertEqual(run.statements[2].columns, [ResultColumn(name: "a", typeOID: 23, typeName: "int4")])
        XCTAssertEqual(run.statements[3].affectedRows, 2)
        XCTAssertEqual(run.statements[4].rows, [["x"]])
    }

    func testValuesComeBackAsText() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let run = try await s.run("""
        SET TimeZone = 'UTC';
        SELECT NULL::int AS n, 'żółć 🚀' AS u, 1.50::numeric AS num, '2024-01-02 03:04:05+02'::timestamptz AS ts,
               '{"a": [1, 2]}'::jsonb AS j, ARRAY[1, 2] AS ints, ARRAY['a b', NULL] AS texts, '\\x0102'::bytea AS b
        """, rowLimit: nil)
        let result = run.statements[1]
        XCTAssertEqual(result.rows, [[nil, "żółć 🚀", "1.50", "2024-01-02 01:04:05+00", "{\"a\": [1, 2]}", "{1,2}", "{\"a b\",NULL}", "\\x0102"]])
        XCTAssertEqual(result.columns.map(\.typeName), ["int4", "text", "numeric", "timestamptz", "jsonb", "_int4", "_text", "bytea"])
    }

    func testCustomTypeNamesAreLookedUp() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        try await fixture(s)
        let run = try await s.run("SELECT mood, qty FROM dbx_engine.items LIMIT 1", rowLimit: nil)
        // A domain column is described by its base type.
        XCTAssertEqual(run.statements[0].columns.map(\.typeName), ["mood", "int4"])
    }

    func testErrorMidScriptReturnsWhatRanBefore() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        do {
            _ = try await s.run("SELECT 1; SELECT 1/0; SELECT 3", rowLimit: nil)
            XCTFail("no error")
        } catch let failure as ScriptFailure {
            XCTAssertEqual(failure.error.sqlState, "22012")
            XCTAssertEqual(failure.partial.statements.map(\.commandTag), ["SELECT 1"])
        }
        // The session is usable afterwards.
        let value169 = try await s.run("SELECT 4", rowLimit: nil).statements.first?.rows
        XCTAssertEqual(value169, [["4"]])
    }

    func testNotices() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let run = try await s.run("DO $$ BEGIN RAISE NOTICE 'x'; RAISE WARNING 'careful' USING HINT = 'h'; END $$", rowLimit: nil)
        XCTAssertEqual(run.notices, [ServerNotice(severity: "NOTICE", message: "x"), ServerNotice(severity: "WARNING", message: "careful", hint: "h")])
        XCTAssertEqual(run.statements.map(\.commandTag), ["DO"])
    }

    func testRowLimitKeepsTheFirstRowsAndReadsTheRest() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let run = try await s.run("SELECT g FROM generate_series(1, 1000) g; SELECT 2", rowLimit: 10)
        XCTAssertEqual(run.statements[0].rows.count, 10)
        XCTAssertEqual(run.statements[0].rows.first, ["1"])
        XCTAssertTrue(run.statements[0].truncated)
        XCTAssertEqual(run.statements[0].commandTag, "SELECT 1000")
        XCTAssertFalse(run.statements[1].truncated)
        XCTAssertEqual(run.statements[1].rows, [["2"]])
    }

    func testCopyOutAndCopyInRefused() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let out = try await s.run("COPY (SELECT g, 'a' FROM generate_series(1, 3) g) TO STDOUT", rowLimit: nil)
        XCTAssertEqual(out.statements[0].rows, [["1\ta"], ["2\ta"], ["3\ta"]])
        XCTAssertEqual(out.statements[0].commandTag, "COPY 3")
        do {
            _ = try await s.run("CREATE TEMP TABLE c (a int); COPY c FROM STDIN", rowLimit: nil)
            XCTFail("COPY FROM STDIN ran")
        } catch let failure as ScriptFailure {
            XCTAssertTrue(failure.error.message.contains("STDIN"), failure.error.message)
        }
        let value204 = try await s.run("SELECT 1", rowLimit: nil).statements.count
        XCTAssertEqual(value204, 1)
    }

    func testCancelStopsASleepQuickly() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let started = Date()
        let running = Task { try await s.run("SELECT pg_sleep(30)", rowLimit: nil) }
        try await Task.sleep(nanoseconds: 300_000_000)
        await s.cancel()
        do {
            _ = try await running.value
            XCTFail("pg_sleep finished")
        } catch let failure as ScriptFailure {
            XCTAssertEqual(failure.error.sqlState, "57014")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let value221 = try await s.run("SELECT 1", rowLimit: nil).statements.first?.rows
        XCTAssertEqual(value221, [["1"]])
    }

    func testStatementsOnOneSessionAreSerialized() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        let results = try await withThrowingTaskGroup(of: String?.self) { group in
            for i in 0..<20 {
                group.addTask { try await s.run("SELECT \(i)::text || pg_sleep(0.01)::text", rowLimit: nil).statements.first?.rows.first?.first ?? nil }
            }
            return try await group.reduce(into: [String?]()) { $0.append($1) }
        }
        XCTAssertEqual(Set(results.compactMap { $0 }), Set((0..<20).map(String.init)))
    }

    func testDroppedConnectionMarksTheSessionClosed() async throws {
        let s = try await connect()
        let admin = try await connect()
        defer { Task { await admin.close() } }
        let pid = try await s.run("SELECT pg_backend_pid()", rowLimit: nil).statements[0].rows[0][0]!
        let running = Task { try await s.run("SELECT pg_sleep(10)", rowLimit: nil) }
        try await Task.sleep(nanoseconds: 200_000_000)
        _ = try await admin.run("SELECT pg_terminate_backend(\(pid))", rowLimit: nil)
        do {
            _ = try await running.value
            XCTFail("survived a terminated backend")
        } catch let failure as ScriptFailure {
            XCTAssertEqual(failure.error.sqlState, "57P01")
        } catch is DatabaseClientError {}
        XCTAssertTrue(s.isClosed)
        do {
            _ = try await s.run("SELECT 1", rowLimit: nil)
            XCTFail("ran on a closed session")
        } catch is DatabaseClientError {}
    }

    func testReadOnlyConnectionRefusesWrites() async throws {
        let admin = try await connect()
        defer { Task { await admin.close() } }
        _ = try await admin.run("CREATE TABLE IF NOT EXISTS public.dbx_engine_ro (a int)", rowLimit: nil)
        let ro = try await connect(writes: .readOnly)
        defer { Task { await ro.close() } }
        do {
            _ = try await ro.run("INSERT INTO public.dbx_engine_ro VALUES (1)", rowLimit: nil)
            XCTFail("a read-only connection wrote")
        } catch let failure as ScriptFailure {
            XCTAssertEqual(failure.error.sqlState, "25006")
        }
    }

    // MARK: - Introspection

    func testIntrospectionOfTheFixtureSchema() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        try await fixture(s)
        _ = try await s.run("ANALYZE dbx_engine.items", rowLimit: nil)
        let snapshot = try await SchemaIntrospector.load(from: s, schemas: ["dbx_engine"])
        XCTAssertEqual(snapshot.schemas.map(\.name), ["dbx_engine"])
        let schema = snapshot.schemas[0]
        XCTAssertEqual(schema.relations.map(\.name), ["happy_items", "items", "parents"])
        let items = try XCTUnwrap(snapshot.relation(schema: "dbx_engine", name: "items"))
        XCTAssertEqual(items.kind, .table)
        XCTAssertEqual(items.estimatedRows, 3)
        XCTAssertGreaterThan(items.sizeBytes ?? 0, 0)
        XCTAssertEqual(items.columns.map(\.name), ["id", "parent_id", "mood", "created_at", "qty"])
        XCTAssertTrue(items.columns[0].isPrimaryKey)
        XCTAssertFalse(items.columns[0].nullable)
        XCTAssertEqual(items.columns[1].references, "dbx_engine.parents.id")
        XCTAssertEqual(items.columns[2].type, "dbx_engine.mood")
        XCTAssertEqual(items.columns[2].defaultExpression, "'meh'::dbx_engine.mood")
        XCTAssertEqual(items.columns[3].type, "timestamp with time zone")
        XCTAssertEqual(items.foreignKeys.first?.onDelete, "CASCADE")
        XCTAssertEqual(items.foreignKeys.first?.referencedColumns, ["id"])
        XCTAssertEqual(Set(items.indexes.map(\.name)), ["items_pkey", "items_created_idx"])
        XCTAssertTrue(items.indexes.first { $0.name == "items_pkey" }?.isPrimary ?? false)
        XCTAssertEqual(snapshot.relation(schema: "dbx_engine", name: "parents")?.comment, "the parents")
        XCTAssertEqual(snapshot.relation(schema: "dbx_engine", name: "happy_items")?.kind, .view)
        XCTAssertEqual(schema.functions.map { "\($0.name)(\($0.arguments)) \($0.returns) \($0.kind)" }, ["double_it(x integer) integer function"])
        XCTAssertEqual(Set(schema.sequences), ["parents_id_seq", "tickets"])
        XCTAssertEqual(schema.types.map { "\($0.name):\($0.kind)" }, ["mood:enum", "pair:composite", "positive:domain"])
        XCTAssertEqual(schema.types.first?.enumLabels, ["happy", "sad", "meh"])

        // Default filter: every user schema, no pg_* / information_schema, no
        // extension members (pg_stat_statements lives in public).
        let all = try await SchemaIntrospector.load(from: s, schemas: [])
        XCTAssertTrue(all.schemas.contains { $0.name == "dbx_engine" })
        XCTAssertFalse(all.schemas.contains { $0.name.hasPrefix("pg_") || $0.name == "information_schema" })
        XCTAssertFalse(all.schemas.flatMap(\.relations).contains { $0.name == "pg_stat_statements" })
    }

    func testIntrospectionOfThreeHundredTablesIsFast() async throws {
        let s = try await connect()
        defer { Task { await s.close() } }
        _ = try await s.run("""
        DROP SCHEMA IF EXISTS dbx_wide CASCADE;
        CREATE SCHEMA dbx_wide;
        DO $$ BEGIN
          FOR i IN 1..300 LOOP
            EXECUTE format('CREATE TABLE dbx_wide.t%s (id bigserial PRIMARY KEY, a text, b int8 REFERENCES dbx_wide.t1 (id), c timestamptz DEFAULT now())', i);
            EXECUTE format('CREATE INDEX ON dbx_wide.t%s (a)', i);
          END LOOP;
        END $$
        """, rowLimit: nil)
        let started = Date()
        let snapshot = try await SchemaIntrospector.load(from: s, schemas: ["dbx_wide"])
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(snapshot.schemas.first?.relations.count, 300)
        XCTAssertEqual(snapshot.schemas.first?.relations.last?.columns.count, 4)
        XCTAssertLessThan(elapsed, 1.5)
        _ = try await s.run("DROP SCHEMA dbx_wide CASCADE", rowLimit: nil)
    }

    // MARK: - Store execution

    @MainActor
    private func store(repository: DatabasesRepository? = nil, writes: WritePolicy = .askEachTime) throws -> (DatabaseExplorerStore, UUID) {
        let store = DatabaseExplorerStore(repository: repository, connector: PostgresConnector())
        let c = try connection(writes: writes)
        store.save(c)
        return (store, c.id)
    }

    @MainActor
    func testDescribeParametersReturnsServerTypes() async throws {
        let (store, id) = try store()
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))
        let params = try await store.describeParameters(
            "SELECT * FROM dbx_engine.items WHERE id = :id AND created_at > :since AND mood = :mood AND qty > $1", on: id)
        XCTAssertEqual(params.map(\.name), ["1", "id", "since", "mood"])
        XCTAssertEqual(params.map(\.type), ["integer", "uuid", "timestamp with time zone", "dbx_engine.mood"])
        // The probe left nothing prepared behind.
        let left = try await store.execute("SELECT count(*) FROM pg_prepared_statements", on: id, role: .background)
        XCTAssertEqual(left.statements[0].rows, [["0"]])
    }

    @MainActor
    func testRunConsoleRunsAScriptWithParametersStatementByStatement() async throws {
        let (store, id) = try store()
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))
        let sql = """
        SELECT count(*) FROM dbx_engine.items WHERE mood = :mood;
        SELECT 42;
        SELECT id FROM dbx_engine.items WHERE mood = :mood AND qty > $1 ORDER BY id -- trailing
        """
        let out = try await store.runConsole(sql, parameters: ["mood": "happy", "1": "0"], on: id)
        XCTAssertEqual(out.run.statements.count, 3)
        XCTAssertEqual(out.run.statements[0].rows, [["2"]])
        XCTAssertEqual(out.run.statements[1].rows, [["42"]])
        XCTAssertEqual(out.sentText.components(separatedBy: "EXECUTE orc_").count, 3, out.sentText)

        do {
            _ = try await store.runConsole("SELECT :n::int; SELECT 1/0; SELECT 3", parameters: ["n": "7"], on: id)
            XCTFail("expected a failure")
        } catch let failure as ScriptFailure {
            XCTAssertEqual(failure.partial.statements.first?.rows, [["7"]])
            XCTAssertEqual(failure.error.sqlState, "22012")
        }
    }

    @MainActor
    func testRunConsolePreparesOnceThenExecutes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-engine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repository = try DatabasesRepository(at: dir.appendingPathComponent("databases.sqlite"))
        let (store, id) = try store(repository: repository)
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))
        let sql = "SELECT id FROM dbx_engine.items WHERE mood = :mood AND (:after::timestamptz IS NULL OR created_at > :after) ORDER BY id"

        let first = try await store.runConsole(sql, parameters: ["mood": "happy", "after": nil], on: id)
        XCTAssertTrue(first.sentText.hasPrefix("PREPARE orc_"), first.sentText)
        XCTAssertTrue(first.sentText.contains("(dbx_engine.mood, timestamp with time zone) AS"), first.sentText)
        XCTAssertTrue(first.sentText.hasSuffix("('happy', NULL)"), first.sentText)
        XCTAssertEqual(first.run.statements[0].rows.count, 2)

        let second = try await store.runConsole(sql, parameters: ["mood": "happy", "after": "2024-02-15T00:00:00Z"], on: id)
        XCTAssertTrue(second.sentText.hasPrefix("EXECUTE orc_"), second.sentText)
        XCTAssertEqual(second.run.statements[0].rows, [["00000000-0000-0000-0000-000000000003"]])

        let prepared = try await store.execute("SELECT count(*) FROM pg_prepared_statements WHERE name LIKE 'orc_%'", on: id)
        XCTAssertEqual(prepared.statements[0].rows, [["1"]])

        // Gone behind our back: prepared again.
        _ = try await store.runConsole("DEALLOCATE ALL", parameters: [:], on: id)
        let third = try await store.runConsole(sql, parameters: ["mood": "sad", "after": nil], on: id)
        XCTAssertTrue(third.sentText.hasPrefix("PREPARE orc_"), third.sentText)
        XCTAssertEqual(third.run.statements[0].rows.count, 1)

        do {
            _ = try await store.runConsole("SELECT 1/0", parameters: [:], on: id)
        } catch is ScriptFailure {}
        let history = try repository.history(projectID: projectID, connectionID: id)
        XCTAssertEqual(history.map(\.outcome), ["error: division by zero", "SELECT 1", "DEALLOCATE ALL", "SELECT 1", "SELECT 2"])
        XCTAssertEqual(history.last?.sql, sql)
    }

    @MainActor
    func testDryRunRollsBackAndReports() async throws {
        let (store, id) = try store()
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))

        let delete = try await store.dryRun("DELETE FROM dbx_engine.items WHERE mood = 'happy'", on: id)
        XCTAssertNil(delete.error)
        XCTAssertEqual(delete.statements, [DryRunSummary.Statement(commandTag: "DELETE 2", affectedRows: 2)])
        XCTAssertEqual(delete.sample?.rows.count, 2)
        XCTAssertEqual(delete.sample?.columns.first?.name, "id")

        let script = try await store.dryRun("""
        UPDATE dbx_engine.items SET mood = 'sad';
        DO $$ BEGIN RAISE NOTICE 'hi'; END $$;
        INSERT INTO dbx_engine.parents (name) VALUES ('p2')
        """, on: id)
        XCTAssertEqual(script.statements.map(\.commandTag), ["UPDATE 3", "DO", "INSERT 0 1"])
        XCTAssertNil(script.sample)
        XCTAssertEqual(script.notices.map(\.message), ["hi"])

        let failing = try await store.dryRun("UPDATE dbx_engine.items SET mood = 'sad'; UPDATE dbx_engine.nope SET a = 1", on: id)
        XCTAssertEqual(failing.statements.map(\.commandTag), ["UPDATE 3"])
        XCTAssertTrue(failing.error?.contains("42P01") ?? false, failing.error ?? "")

        let control = try await store.dryRun("DELETE FROM dbx_engine.items; COMMIT", on: id)
        XCTAssertNotNil(control.error)

        let check = try await store.execute("SELECT mood::text, count(*) FROM dbx_engine.items GROUP BY 1 ORDER BY 1; SELECT count(*) FROM dbx_engine.parents",
                                            on: id, role: .background)
        XCTAssertEqual(check.statements[0].rows, [["happy", "2"], ["sad", "1"]])
        XCTAssertEqual(check.statements[1].rows, [["1"]])
        // Nothing left open on the background session.
        let value406 = try await store.execute("SELECT now() = statement_timestamp()", on: id, role: .background).statements[0].rows
        XCTAssertEqual(value406, [["t"]])
    }

    /// The shape of a hand-written prod fix: its own BEGIN … COMMIT around a
    /// temp table and a DO block that checks the row count.
    private static let wrappedFix = """
    BEGIN;
    CREATE TEMP TABLE fix ON COMMIT DROP AS
      SELECT id FROM dbx_engine.items WHERE mood = 'happy';
    DO $$
    DECLARE changed int;
    BEGIN
      UPDATE dbx_engine.items i SET mood = 'meh' FROM fix f WHERE i.id = f.id;
      GET DIAGNOSTICS changed = ROW_COUNT;
      IF changed <> 2 THEN
        RAISE EXCEPTION 'expected 2 items, changed %', changed;
      END IF;
    END $$;
    COMMIT;
    """

    @MainActor
    func testAScriptWithItsOwnBeginCommitDryRunsAndRunsWhenApproved() async throws {
        let (store, id) = try store()
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))

        let dry = try await store.dryRun(Self.wrappedFix, on: id)
        XCTAssertNil(dry.error, dry.error ?? "")
        XCTAssertEqual(dry.statements.map(\.commandTag), ["SELECT 2", "DO"])

        let waiting = Task { await store.requestApproval(connectionID: id, sql: Self.wrappedFix, reason: nil, origin: nil) }
        var pending: WriteApproval?
        for _ in 0..<300 where pending == nil {
            pending = store.pendingApprovals.values.first?.first
            if pending == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        let approval = try XCTUnwrap(pending)
        store.decide(approval.id, approve: true, note: nil)
        let done = await waiting.value
        XCTAssertEqual(done.status, .approved, done.outcome ?? "")
        XCTAssertEqual(store.approvalRun(approval.id)?.completed, 2)

        let moods = try await store.execute("SELECT mood::text, count(*) FROM dbx_engine.items GROUP BY 1 ORDER BY 1", on: id, role: .background)
        XCTAssertEqual(moods.statements[0].rows, [["meh", "2"], ["sad", "1"]])
        let open = try await store.execute("SELECT now() = statement_timestamp()", on: id, role: .background).statements[0].rows
        XCTAssertEqual(open, [["t"]], "no transaction left open")
    }

    @MainActor
    func testCancellingAnApprovedRunRollsItBack() async throws {
        let (store, id) = try store()
        defer { store.disconnect(id) }
        try await fixture(try await store.session(id))

        let sql = "UPDATE dbx_engine.items SET mood = 'meh'; SELECT pg_sleep(30)"
        let waiting = Task { await store.requestApproval(connectionID: id, sql: sql, reason: nil, origin: nil) }
        var pending: WriteApproval?
        for _ in 0..<3000 where pending == nil {
            pending = store.pendingApprovals.values.first?.first
            if pending == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        let approval = try XCTUnwrap(pending)
        store.decide(approval.id, approve: true, note: nil)
        for _ in 0..<500 where store.approvalRun(approval.id)?.completed != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.approvalRun(approval.id)?.current, "SELECT pg_sleep(30)")
        try await Task.sleep(nanoseconds: 200_000_000)
        store.cancelApprovalRun(approval.id)
        let started = Date()
        let done = await waiting.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(done.status, .failed)
        XCTAssertTrue(done.outcome?.hasPrefix("Cancelled after") ?? false, done.outcome ?? "")
        guard case .finished(false, _) = store.approvalRun(approval.id)?.phase else { return XCTFail("not finished") }

        let moods = try await store.execute("SELECT mood::text, count(*) FROM dbx_engine.items GROUP BY 1 ORDER BY 1", on: id, role: .background)
        XCTAssertEqual(moods.statements[0].rows, [["happy", "2"], ["sad", "1"]], "rolled back")
    }
}
