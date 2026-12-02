import XCTest
@testable import OrchestratorCore

final class WorktreeIconDesignerTests: XCTestCase {
    private let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" stroke="#ffffff"><circle cx="12" cy="12" r="8"/></svg>"##

    func testParsesNewIcon() throws {
        let reply = """
        Here you go:
        {"decision":"new","description":"A stopwatch with a check mark: speed, performance, tests.","keywords":["Speed","tests"],"svg":\(try jsonString(svg))}
        """
        XCTAssertEqual(WorktreeIconDesigner.parse(reply, catalogIDs: []),
                       .new(svg: svg, description: "A stopwatch with a check mark: speed, performance, tests.",
                            keywords: ["speed", "tests"]))
    }

    func testParsesReuseOfKnownIDOnly() {
        let reply = #"{"decision":"reuse","id":"abc","reason":"same concept"}"#
        XCTAssertEqual(WorktreeIconDesigner.parse(reply, catalogIDs: ["abc"]), .reuse(id: "abc", reason: "same concept"))
        XCTAssertNil(WorktreeIconDesigner.parse(reply, catalogIDs: ["other"]))
    }

    func testRejectsGarbage() {
        XCTAssertNil(WorktreeIconDesigner.parse("no json here", catalogIDs: []))
        XCTAssertNil(WorktreeIconDesigner.parse(#"{"decision":"new","description":"x","svg":"<div/>"}"#, catalogIDs: []))
    }

    func testSanitize() {
        XCTAssertEqual(WorktreeIconDesigner.sanitize("  \(svg)\n"), svg)
        XCTAssertNil(WorktreeIconDesigner.sanitize(#"<svg><script>alert(1)</script></svg>"#))
        XCTAssertNil(WorktreeIconDesigner.sanitize(#"<svg><image href="http://x/y.png"/></svg>"#))
        XCTAssertNil(WorktreeIconDesigner.sanitize(#"<svg onload="x()"><path d="M0 0"/></svg>"#))
        XCTAssertNil(WorktreeIconDesigner.sanitize(#"<svg><rect fill="url(#g)"/></svg>"#))
        XCTAssertEqual(WorktreeIconDesigner.sanitize(#"<svg viewBox="0 0 24 24"><path d="M0 0"/></svg>"#),
                       #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M0 0"/></svg>"#)
    }

    func testInputListsCatalog() {
        let icon = WorktreeIcon(id: "i1", description: "A server with a warning sign", keywords: ["errors", "backend"],
                                createdAt: Date(), lastUsedAt: Date(), names: ["backend-errors"], reuseCount: 0)
        let input = WorktreeIconDesigner.input(name: "api-failures", branch: "feature/api", catalog: [icon])
        XCTAssertTrue(input.contains("Worktree name: api-failures"))
        XCTAssertTrue(input.contains("Branch: feature/api"))
        XCTAssertTrue(input.contains("- id: i1 | A server with a warning sign | keywords: errors, backend"))
        XCTAssertTrue(WorktreeIconDesigner.input(name: "x", branch: nil, catalog: []).contains("CATALOG: empty"))
    }

    private func jsonString(_ s: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: [s]), as: UTF8.self).dropFirst().dropLast().description
    }

}

@MainActor
final class WorktreeIconServiceTests: XCTestCase {
    private var dir: String!

    override func setUp() {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("worktree-icons-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20"/></svg>"#

    func testGeneratesThenReusesAndLogs() async {
        var calls: [(String, Int)] = []
        let library = WorktreeIconLibrary(directory: dir)
        let service = WorktreeIconService(library: library) { name, _, catalog in
            calls.append((name, catalog.count))
            if let first = catalog.first { return .reuse(id: first.id, reason: "same idea") }
            return .new(svg: self.svg, description: "A line", keywords: ["line"])
        }
        service.request(path: "/wt/a", name: "a", branch: "a")
        service.request(path: "/wt/b", name: "b", branch: nil)
        service.request(path: "/wt/a", name: "a", branch: "a")  // queued already
        await service.idle()

        XCTAssertEqual(calls.map(\.0), ["a", "b"])
        XCTAssertEqual(calls.map(\.1), [0, 1])  // b saw a's icon
        let id = service.iconID(forPath: "/wt/a")
        XCTAssertNotNil(id)
        XCTAssertEqual(service.iconID(forPath: "/wt/b"), id)
        XCTAssertEqual(library.icon(id: id!)?.reuseCount, 1)
        XCTAssertEqual(library.icon(id: id!)?.names, ["a", "b"])
        XCTAssertEqual(library.logEntries().map(\.event), [.generated, .reused])

        // A fresh service on the same directory serves the cache, no Claude.
        let reloaded = WorktreeIconService(library: WorktreeIconLibrary(directory: dir)) { _, _, _ in nil }
        reloaded.request(path: "/wt/b", name: "b", branch: nil)
        XCTAssertEqual(reloaded.iconID(forPath: "/wt/b"), id)
    }

    func testFailureIsLoggedAndNotRetried() async {
        var calls = 0
        let service = WorktreeIconService(library: WorktreeIconLibrary(directory: dir)) { _, _, _ in
            calls += 1; return nil
        }
        service.request(path: "/wt/a", name: "a", branch: nil)
        await service.idle()
        service.request(path: "/wt/a", name: "a", branch: nil)
        await service.idle()
        XCTAssertEqual(calls, 1)
        XCTAssertNil(service.iconID(forPath: "/wt/a"))
        XCTAssertEqual(service.library.logEntries().map(\.event), [.failed])
    }

    func testExpiryAfterThirtyDaysUnused() throws {
        let library = WorktreeIconLibrary(directory: dir)
        let start = Date(timeIntervalSince1970: 1_000_000)
        let old = try library.add(svg: svg, description: "old", keywords: [], name: "old", path: "/wt/old", now: start)
        let fresh = try library.add(svg: svg, description: "fresh", keywords: [], name: "fresh", path: "/wt/fresh", now: start)
        library.touch(fresh.id, now: start.addingTimeInterval(20 * 86400))

        XCTAssertEqual(library.pruneExpired(now: start.addingTimeInterval(29 * 86400)), [])
        let expired = library.pruneExpired(now: start.addingTimeInterval(31 * 86400))
        XCTAssertEqual(expired.map(\.id), [old.id])
        XCTAssertNil(library.assignedIcon(forPath: "/wt/old"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.svgPath(for: old.id)))
        XCTAssertEqual(library.assignedIcon(forPath: "/wt/fresh")?.id, fresh.id)
        XCTAssertEqual(library.logEntries().last?.event, .expired)

        // Persisted: a reload sees the same state.
        let reloaded = WorktreeIconLibrary(directory: dir)
        XCTAssertEqual(reloaded.icons.map(\.id), [fresh.id])
    }
}
