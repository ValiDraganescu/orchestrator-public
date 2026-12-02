import XCTest
@testable import OrchestratorDatabases

final class SQLScriptTests: XCTestCase {
    func testSplitKeepsSemicolonsInsideStringsAndBodies() {
        let script = """
        SELECT 'a;b'; -- c;d
        CREATE FUNCTION f() RETURNS int AS $$ SELECT 1; $$ LANGUAGE sql;
        /* x; */ UPDATE t SET a = 1
        """
        let parts = SQLScript.split(script)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[0], "SELECT 'a;b'")
        XCTAssertTrue(parts[1].hasSuffix("LANGUAGE sql"))
        XCTAssertTrue(parts[2].hasSuffix("UPDATE t SET a = 1"))
    }

    func testClassify() {
        XCTAssertEqual(SQLScript.classify("select * from t"), .read)
        XCTAssertEqual(SQLScript.classify("WITH x AS (DELETE FROM t RETURNING *) SELECT * FROM x"), .write)
        XCTAssertEqual(SQLScript.classify("WITH x AS (SELECT 1) SELECT * FROM x"), .read)
        XCTAssertEqual(SQLScript.classify("EXPLAIN SELECT 1"), .read)
        XCTAssertEqual(SQLScript.classify("EXPLAIN ANALYZE DELETE FROM t"), .write)
        XCTAssertEqual(SQLScript.classify("SELECT a INTO t2 FROM t"), .write)
        XCTAssertEqual(SQLScript.classify("update t set a = 1"), .write)
        XCTAssertEqual(SQLScript.classify("CREATE INDEX i ON t (a)"), .ddl)
        XCTAssertEqual(SQLScript.classify("TRUNCATE t"), .ddl)
        XCTAssertEqual(SQLScript.classify("COPY t TO STDOUT"), .read)
        XCTAssertTrue(SQLScript.isReadOnly("select 1; show work_mem"))
        XCTAssertFalse(SQLScript.isReadOnly("select 1; delete from t"))
    }

    func testParametersIgnoreCastsStringsAndAssignments() {
        let sql = "SELECT :a::text, ':b', $1, x := 1, \"c:d\" FROM t WHERE id = :id AND y = :a -- :z"
        XCTAssertEqual(SQLScript.parameters(sql), ["a", "1", "id"])
    }

    func testNumberedRewritesNamedParameters() {
        let (sql, names) = SQLScript.numbered("SELECT * FROM t WHERE a = :a AND b = :b AND c = :a::int")
        XCTAssertEqual(sql, "SELECT * FROM t WHERE a = $1 AND b = $2 AND c = $1::int")
        XCTAssertEqual(names, ["a", "b"])
    }

    func testLiteralAndIdentifierQuoting() {
        XCTAssertEqual(SQLLiteral.quote("it's"), "'it''s'")
        XCTAssertEqual(SQLLiteral.quote("a\\b"), "E'a\\\\b'")
        XCTAssertEqual(SQLIdentifier.quote("invoices"), "invoices")
        XCTAssertEqual(SQLIdentifier.quote("Invoices"), "\"Invoices\"")
        XCTAssertEqual(SQLIdentifier.quote("user"), "\"user\"")
    }

    func testPGPassMatching() {
        let text = "#comment\nlocalhost:5432:billing:app:se\\:cret\n*:*:*:*:fallback\n"
        XCTAssertEqual(PGPass.match(text, host: "localhost", port: 5432, database: "billing", user: "app"), "se:cret")
        XCTAssertEqual(PGPass.match(text, host: "db", port: 6543, database: "x", user: "y"), "fallback")
    }
}
