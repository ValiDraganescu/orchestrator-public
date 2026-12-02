import XCTest
@testable import OrchestratorDatabases

final class SavedQueryFileTests: XCTestCase {
    func testRenderParseRoundTrip() {
        let q = SavedQuery(id: "support/customer-invoices", name: "Customer invoices", folder: "Support",
                           description: "Open invoices.\nNewest first.", connectionName: "Prod",
                           sql: "select * from invoices where customer_id = :customer_id",
                           parameters: [QueryParameter(name: "customer_id", type: "uuid")],
                           author: .agent(name: "DB agent", project: "billing"),
                           updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let text = SavedQueryFile.render(q)
        XCTAssertEqual(text, """
        -- @name Customer invoices
        -- @folder Support
        -- @description Open invoices.
        -- @description Newest first.
        -- @connection Prod
        -- @param customer_id uuid
        -- @author agent DB agent (billing)
        -- @updated 2027-01-15T08:00:00Z

        select * from invoices where customer_id = :customer_id

        """)
        XCTAssertEqual(SavedQueryFile.parse(text, id: q.id), q)
    }

    func testHandEditedHeaderIsReadTolerantly() {
        let text = """
          --  @NAME   Late orders
        --@Param :day date
        -- @unknown whatever
        -- @Author agent tax report [app]
        -- not a header line: the SQL's own comment
        select * from orders where due < :day and region = :region
        """
        let q = SavedQueryFile.parse(text, id: "ops/late-orders")
        XCTAssertEqual(q.name, "Late orders")
        XCTAssertEqual(q.folder, "Ops", "folder from the path")
        XCTAssertEqual(q.author, .agent(name: "tax report", project: "app"))
        XCTAssertEqual(q.parameters, [QueryParameter(name: "day", type: "date"), QueryParameter(name: "region")])
        XCTAssertTrue(q.sql.hasPrefix("-- not a header line"))
    }

    func testFileWithoutHeaderIsAllSQL() {
        let q = SavedQueryFile.parse("select 1\n", id: "daily-check")
        XCTAssertEqual(q.name, "Daily check")
        XCTAssertNil(q.folder)
        XCTAssertEqual(q.sql, "select 1")
        XCTAssertEqual(q.author, .user)
    }

    func testIDsAreSlugs() {
        XCTAssertEqual(SavedQueryPaths.id(folder: "Support / Tier 2", name: "Customer's invoices (open)"), "support/tier-2/customer-s-invoices-open")
        XCTAssertEqual(SavedQueryPaths.id(folder: nil, name: "Über Café"), "uber-cafe")
        XCTAssertEqual(SavedQueryPaths.id(folder: "", name: "!!!"), "query")
    }

    func testLoadScansTheQueriesFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-sq-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent(".orchestrator/queries/seeds")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "-- @name Users\nselect 1".write(to: dir.appendingPathComponent("users.sql"), atomically: true, encoding: .utf8)
        try "not sql".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "select 2".write(to: root.appendingPathComponent(".orchestrator/queries/top.sql"), atomically: true, encoding: .utf8)
        let all = SavedQueryPaths.load(projectRoot: root.path)
        XCTAssertEqual(all.map(\.id), ["top", "seeds/users"])
        XCTAssertEqual(all.last?.folder, "Seeds")
    }
}

final class DatabaseShapeTests: XCTestCase {
    func testArrayTextParse() {
        XCTAssertEqual(PGArrayText.parse("{a,\"b c\",NULL,\"NULL\",\"x\\\"y\"}"), ["a", "b c", nil, "NULL", "x\"y"])
        XCTAssertEqual(PGArrayText.parse("{{1,2},{3,4}}"), ["{1,2}", "{3,4}"])
        XCTAssertEqual(PGArrayText.parse("{}"), [])
        XCTAssertEqual(PGArrayText.parse("nope"), [])
    }

    func testTextValuesAreMaskedAndFanOutComputed() {
        let tables: DatabaseShape.Rows = [["public", "customers", "1000"], ["public", "orders", "5000"]]
        let stats: DatabaseShape.Rows = [
            ["public", "customers", "email", "text", "b", "S", "0", "-1", "24", "{a@x.io,bob@y.com}", "{0.01,0.002}", "{a@a.io,z@z.io}", "0.1"],
            ["public", "customers", "plan", "plan_kind", "e", "E", "0", "3", "4", "{free,pro}", "{0.8,0.15}", nil, "0.9"],
            ["public", "orders", "customer_id", "integer", "b", "N", "0.2", "800", "4", "{17}", "{0.01}", "{1,500,1000}", "0.5"],
        ]
        let fks: DatabaseShape.Rows = [["public", "orders", "public", "customers", "orders_customer_fk", "customer_id"]]
        let out = DatabaseShape.build(tables: tables, stats: stats, foreignKeys: fks, wanted: [])
        XCTAssertEqual(out.count, 2)
        let customers = out[0]["columns"] as? [[String: Any]] ?? []
        let email = customers[0]
        let mcv = email["most_common"] as? [[String: Any]] ?? []
        XCTAssertNil(mcv[0]["value"], "text values never leave")
        XCTAssertEqual(mcv[0]["length"] as? Int, 6)
        XCTAssertEqual(mcv[0]["freq"] as? Double, 0.01)
        XCTAssertEqual((email["histogram"] as? [String: Any])?["masked"] as? Bool, true)
        let plan = customers[1]
        XCTAssertEqual((plan["most_common"] as? [[String: Any]])?.first?["value"] as? String, "free", "enum labels are categories")

        let fk = (out[1]["foreign_keys"] as? [[String: Any]])?.first
        XCTAssertEqual(fk?["avg_children_per_parent"] as? Double, 5, "5000 × 0.8 / 800")
        XCTAssertEqual(fk?["parents_with_children"] as? Int64, 800)
        XCTAssertEqual(fk?["share_of_parents_with_children"] as? Double, 0.8)
        let ids = (out[1]["columns"] as? [[String: Any]])?.first
        XCTAssertEqual(ids?["histogram"] as? [String], ["1", "500", "1000"])
    }

    func testFilterBySchemaQualifiedName() {
        let tables: DatabaseShape.Rows = [["public", "t", "1"], ["audit", "t", "2"]]
        let out = DatabaseShape.build(tables: tables, stats: [], foreignKeys: [], wanted: [("audit", "t")])
        XCTAssertEqual(out.map { $0["schema"] as? String }, ["audit"])
    }
}
