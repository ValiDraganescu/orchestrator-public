import XCTest
@testable import OrchestratorDatabases

/// The view-model helpers behind Library ▸ Databases (`DatabaseWorkspace+UI`).
final class DatabaseWorkspaceUITests: XCTestCase {
    // MARK: Statement at the caret

    func testStatementAtCaretPicksTheStatementItIsIn() {
        let text = "SELECT 1;\nSELECT 'a;b' AS x;\n\nUPDATE t SET a = 2"
        let ns = text as NSString
        XCTAssertEqual(SQLScript.statement(atUTF16: 3, in: text)?.sql, "SELECT 1")
        // Right after the `;` still belongs to the statement it ends.
        XCTAssertEqual(SQLScript.statement(atUTF16: ns.range(of: ";").location + 1, in: text)?.sql, "SELECT 1")
        XCTAssertEqual(SQLScript.statement(atUTF16: ns.range(of: "AS x").location, in: text)?.sql, "SELECT 'a;b' AS x")
        XCTAssertEqual(SQLScript.statement(atUTF16: ns.length, in: text)?.sql, "UPDATE t SET a = 2")
    }

    func testStatementAtCaretInTheBlankTailIsTheLastOne() {
        let text = "SELECT 1;\nSELECT 2;\n\n\n"
        XCTAssertEqual(SQLScript.statement(atUTF16: (text as NSString).length, in: text)?.sql, "SELECT 2")
        XCTAssertNil(SQLScript.statement(atUTF16: 0, in: "  -- only a comment\n"))
    }

    func testStatementSpansSkipCommentOnlyPiecesAndCountUTF16() {
        let text = "-- é intro\nSELECT 'ü' ; /* x */ ; SELECT 2"
        let spans = SQLScript.statementSpans(text)
        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual((text as NSString).substring(with: spans[0].range), "-- é intro\nSELECT 'ü'")
        XCTAssertEqual((text as NSString).substring(with: spans[1].range), "SELECT 2")
    }

    // MARK: URLs

    func testPostgresURLParse() throws {
        let u = try XCTUnwrap(PostgresURL.parse("postgres://billing_app:p%40ss@db.local:6543/billing_dev?sslmode=require"))
        XCTAssertEqual(u.host, "db.local")
        XCTAssertEqual(u.port, 6543)
        XCTAssertEqual(u.database, "billing_dev")
        XCTAssertEqual(u.user, "billing_app")
        XCTAssertEqual(u.password, "p@ss")
        XCTAssertEqual(u.sslMode, .require)
        let bare = try XCTUnwrap(PostgresURL.parse("postgresql://me@/app"))
        XCTAssertEqual(bare.host, "localhost")
        XCTAssertEqual(bare.port, 5432)
        XCTAssertNil(PostgresURL.parse("mysql://x@y/z"))
    }

    func testDetectInDotEnvPrefersDatabaseURL() throws {
        let text = """
        # local
        REDIS_URL=redis://localhost
        READ_URL="postgres://ro@localhost/app"
        export DATABASE_URL=postgres://app@localhost:5432/app_dev
        """
        let hit = try XCTUnwrap(PostgresURL.detect(inDotEnv: text))
        XCTAssertEqual(hit.variable, "DATABASE_URL")
        XCTAssertEqual(PostgresURL.parse(hit.url)?.database, "app_dev")
        XCTAssertEqual(PostgresURL.detect(inDotEnv: "READ_URL=postgres://ro@h/a")?.variable, "READ_URL")
        XCTAssertNil(PostgresURL.detect(inDotEnv: "A=1"))
    }

    // MARK: Tree

    private let projectID = UUID()

    private func fixture() -> (DatabaseConnection, SchemaSnapshot) {
        let conn = DatabaseConnection(projectID: projectID, name: "local", database: "app", user: "me")
        let invoices = RelationInfo(schema: "billing", name: "invoices", kind: .table, estimatedRows: 318_402,
                                    columns: [ColumnInfo(name: "id", type: "uuid", nullable: false, isPrimaryKey: true, position: 1),
                                              ColumnInfo(name: "customer_id", type: "uuid", nullable: false, references: "billing.customers.id", position: 2)],
                                    indexes: [IndexInfo(name: "invoices_pkey", definition: "…", isUnique: true, isPrimary: true)],
                                    foreignKeys: [ForeignKeyInfo(name: "fk", columns: ["customer_id"], referencedSchema: "billing",
                                                                 referencedTable: "customers", referencedColumns: ["id"], onDelete: "restrict")])
        let customers = RelationInfo(schema: "billing", name: "customers", kind: .table, estimatedRows: 12_400)
        let view = RelationInfo(schema: "billing", name: "open_invoices", kind: .view)
        let schema = SchemaInfo(name: "billing", relations: [invoices, customers, view], sequences: ["invoices_seq"],
                                types: [TypeInfo(schema: "billing", name: "invoice_status", kind: "enum", enumLabels: ["draft", "open"])])
        return (conn, SchemaSnapshot(schemas: [schema, SchemaInfo(name: "public")], serverVersion: "17.2"))
    }

    func testTreeShowsOnlyWhatIsExpanded() {
        let (conn, snap) = fixture()
        var expanded: Set<String> = []
        func ids() -> [String] {
            DatabaseTree.rows(connections: [conn], status: [:], schemas: [conn.id: snap], schemaErrors: [:], expanded: expanded, filter: "").map(\.id)
        }
        XCTAssertEqual(ids(), [DatabaseTree.connectionKey(conn.id)])
        expanded.insert(DatabaseTree.connectionKey(conn.id))
        XCTAssertEqual(ids().count, 3, "connection + two schemas")
        expanded.insert(DatabaseTree.schemaKey(conn.id, "billing"))
        // tables, views, sequences, types groups (no functions, no matviews)
        XCTAssertEqual(ids().filter { $0.hasPrefix("group:") }.count, 4)
        expanded.insert(DatabaseTree.groupKey(conn.id, "billing", .tables))
        expanded.insert(DatabaseTree.relationKey(conn.id, "billing", "invoices"))
        let rows = DatabaseTree.rows(connections: [conn], status: [:], schemas: [conn.id: snap], schemaErrors: [:], expanded: expanded, filter: "")
        let columns = rows.filter { if case .column = $0.kind { return true }; return false }
        XCTAssertEqual(columns.count, 2)
        XCTAssertTrue(rows.contains { if case .indexes = $0.kind { return true }; return false })
        XCTAssertEqual(rows.first { $0.id == DatabaseTree.relationKey(conn.id, "billing", "invoices") }?.depth, 3)
    }

    func testTreeFilterKeepsMatchesAndTheirParents() {
        let (conn, snap) = fixture()
        let rows = DatabaseTree.rows(connections: [conn], status: [:], schemas: [conn.id: snap], schemaErrors: [:], expanded: [], filter: "CUST")
        let names: [String] = rows.compactMap { if case .relation(_, let r) = $0.kind { return r.name }; return nil }
        XCTAssertEqual(names, ["customers"])
        XCTAssertTrue(rows.contains { $0.id == DatabaseTree.schemaKey(conn.id, "billing") })
        XCTAssertFalse(rows.contains { $0.id == DatabaseTree.schemaKey(conn.id, "public") }, "a schema without a match is left out")
        XCTAssertTrue(DatabaseTree.rows(connections: [conn], status: [:], schemas: [conn.id: snap], schemaErrors: [:], expanded: [], filter: "nothing-like-it").isEmpty)
    }

    func testTreeNotesWhileReadingAndOnError() {
        let (conn, _) = fixture()
        let expanded: Set<String> = [DatabaseTree.connectionKey(conn.id)]
        let reading = DatabaseTree.rows(connections: [conn], status: [:], schemas: [:], schemaErrors: [:], expanded: expanded, filter: "")
        guard case .note(_, let isError) = reading.last?.kind else { return XCTFail("expected a note") }
        XCTAssertFalse(isError)
        let failed = DatabaseTree.rows(connections: [conn], status: [conn.id: .failed("refused")], schemas: [:], schemaErrors: [:], expanded: expanded, filter: "")
        guard case .note(let text, true) = failed.last?.kind else { return XCTFail("expected an error note") }
        XCTAssertEqual(text, "refused")
    }

    func testShortCount() {
        XCTAssertEqual(DatabaseTree.shortCount(9), "9")
        XCTAssertEqual(DatabaseTree.shortCount(12_400), "12k")
        XCTAssertEqual(DatabaseTree.shortCount(1_200), "1.2k")
        XCTAssertEqual(DatabaseTree.shortCount(318_402), "318k")
        XCTAssertEqual(DatabaseTree.shortCount(1_200_000), "1.2M")
        XCTAssertEqual(DatabaseTree.shortCount(-1), "?")
    }

    func testReferencesAndEnumLookup() {
        let (_, snap) = fixture()
        let refs = snap.references(to: "billing", "customers")
        XCTAssertEqual(refs.map(\.relation.name), ["invoices"])
        XCTAssertEqual(snap.enumType(named: "billing.invoice_status")?.enumLabels, ["draft", "open"])
        XCTAssertEqual(snap.enumType(named: "invoice_status")?.name, "invoice_status")
        XCTAssertNil(snap.enumType(named: "text"))
    }

    // MARK: Results

    private let columns = [ResultColumn(name: "id", typeOID: 23, typeName: "int4"),
                           ResultColumn(name: "name", typeOID: 25, typeName: "text"),
                           ResultColumn(name: "meta", typeOID: 3802, typeName: "jsonb"),
                           ResultColumn(name: "ok", typeOID: 16, typeName: "bool")]
    private let rows: [[String?]] = [["10", "b, \"q\"", "{\"a\": 1}", "t"],
                                     ["9", nil, nil, "f"],
                                     ["100", "a\tb", "[1,2]", nil]]

    func testSortNumbersAsNumbersNullsLast() {
        XCTAssertEqual(ResultSort.order(rows, column: 0, ascending: true, numeric: true), [1, 0, 2])
        XCTAssertEqual(ResultSort.order(rows, column: 0, ascending: false, numeric: true), [2, 0, 1])
        XCTAssertEqual(ResultSort.order(rows, column: 1, ascending: true, numeric: false), [2, 0, 1])
        XCTAssertEqual(ResultSort.order(rows, column: 1, ascending: false, numeric: false), [0, 2, 1])
    }

    func testCopyFormats() {
        XCTAssertEqual(ResultFormat.tsv.render(columns: columns, rows: [rows[2]]), "id\tname\tmeta\tok\n100\ta b\t[1,2]\t")
        XCTAssertEqual(ResultFormat.csv.render(columns: columns, rows: [rows[0]], header: false), "10,\"b, \"\"q\"\"\",\"{\"\"a\"\": 1}\",t\n")
        XCTAssertEqual(ResultFormat.json.render(columns: columns, rows: [rows[0], rows[1]]),
                       "[\n  { \"id\": 10, \"name\": \"b, \\\"q\\\"\", \"meta\": {\"a\":1}, \"ok\": true },\n  { \"id\": 9, \"name\": null, \"meta\": null, \"ok\": false }\n]")
        XCTAssertEqual(ResultFormat.insert.render(columns: columns, rows: [rows[1]], table: "billing.t"),
                       "INSERT INTO billing.t (id, name, meta, ok) VALUES (9, NULL, NULL, false);")
        XCTAssertEqual(ResultFormat.json.render(columns: columns, rows: []), "[]")
    }

    func testPrettyJSONAndNumericColumns() {
        XCTAssertEqual(ResultFormat.prettyJSON("{\"b\":1,\"a\":null}"), "{\n  \"a\" : null,\n  \"b\" : 1\n}")
        XCTAssertNil(ResultFormat.prettyJSON("not json"))
        XCTAssertTrue(columns[0].isNumeric)
        XCTAssertFalse(columns[1].isNumeric)
        XCTAssertTrue(ResultColumn(name: "n", typeOID: 0, typeName: "numeric(10,2)").isNumeric)
    }

    // MARK: Table browse

    func testTableBrowseSQL() {
        let rel = RelationInfo(schema: "Billing", name: "invoices", kind: .table)
        XCTAssertEqual(TableBrowseQuery.sql(rel, where: "", orderBy: "", limit: 101, offset: 0), "SELECT * FROM \"Billing\".invoices LIMIT 101")
        XCTAssertEqual(TableBrowseQuery.sql(rel, where: " status = 'open' ", orderBy: "due_at", limit: 101, offset: 200),
                       "SELECT * FROM \"Billing\".invoices WHERE status = 'open' ORDER BY due_at LIMIT 101 OFFSET 200")
        XCTAssertEqual(TableBrowseQuery.equals("customer_id", "o'brien"), "customer_id = 'o''brien'")
        XCTAssertEqual(TableBrowseQuery.equals("User", nil), "\"User\" IS NULL")
    }

    // MARK: Console tabs

    @MainActor
    func testConsoleTabsOpenNumberAndClose() {
        let w = DatabaseWorkspace(projectID: projectID)
        let conn = UUID()
        w.selectedConnectionID = conn
        w.page = .findings
        let a = w.openConsole(connectionID: nil)
        XCTAssertEqual(a.title, "console 1")
        XCTAssertEqual(a.connectionID, conn, "defaults to the picked connection")
        XCTAssertEqual(w.page, .console)
        let b = w.openConsole(sql: "select 1", connectionID: nil)
        XCTAssertEqual(b.title, "console 2")
        XCTAssertEqual(w.selectedConsoleID, b.id)
        w.closeConsole(b.id)
        XCTAssertEqual(w.selectedConsoleID, a.id)
        w.updateConsole(a.id) { $0.sql = "select 2" }
        XCTAssertEqual(w.selectedConsole?.sql, "select 2")
        w.closeConsole(a.id)
        XCTAssertNil(w.selectedConsoleID)
        XCTAssertEqual(w.openConsole(connectionID: conn).title, "console 1")
    }
}
