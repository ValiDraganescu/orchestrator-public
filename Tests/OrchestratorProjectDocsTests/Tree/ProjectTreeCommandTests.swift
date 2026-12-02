import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorProjectDocs

/// `docs_project_tree` over a real docs checkout (`DocsCheckout.setUp` in a temp repo) and real `node`.
@MainActor
final class ProjectTreeCommandTests: XCTestCase {
    var fixture: GitFixture!
    var docs: URL!
    let project = UUID()

    override func setUp() async throws {
        fixture = try GitFixture()
        AgentDocsFolders.useStorage(fixture.root.appendingPathComponent("ready-folders.json"))
    }

    override func tearDown() async throws {
        AgentDocsFolders.useStorage(nil)
        fixture = nil
    }

    private func handlers(node: (@Sendable () -> String?)? = nil) -> DatabaseCommandHandlers {
        let settings = fixture.root.appendingPathComponent("settings", isDirectory: true)
        let repo = fixture.repo.path
        let project = self.project
        let loader = ProjectTreeLoader(timeout: 30, logDirectory: fixture.root.appendingPathComponent("tree-logs").path,
                                       node: node ?? { NodeLocator.locate() })
        return ProjectDocsControlHandlers.make(
            hooks: ProjectDocsHandlerHooks(mainCheckout: { $0 == project ? repo : nil }),
            checkout: fixture.checkout, owners: FeatureOwners(directory: settings), settingsDirectory: settings, treeLoader: loader)
    }

    private func call(_ args: [String: Any] = [:], node: (@Sendable () -> String?)? = nil) async throws -> [String: Any] {
        var wire: [String: AnyCodable] = [:]
        for (key, value) in args { wire[key] = AnyCodable(value) }
        let result = try await handlers(node: node).handle(Request(cmd: "docs_project_tree", args: wire),
                                                           CommandContext(projectID: project, sessionID: UUID()))
        return try XCTUnwrap(result?.value as? [String: Any])
    }

    private func refusal(_ args: [String: Any] = [:], node: (@Sendable () -> String?)? = nil) async -> String {
        do {
            _ = try await call(args, node: node)
            XCTFail("docs_project_tree should have been refused")
            return ""
        } catch let error as CommandError {
            return error.message
        } catch {
            XCTFail("unexpected \(error)")
            return ""
        }
    }

    private func makeReady(module: String? = TreeFixture.module) async throws {
        docs = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
        guard let module else { return }
        try fixture.write("scripts/routes.mjs", module)
        try fixture.write("project.md", "---\ntree: scripts/routes.mjs\n---\n# Project\n", in: docs)
    }

    func testRefusedUntilTheDocsAreReady() async {
        let message = await refusal()
        XCTAssertTrue(message.hasPrefix("docs_project_tree: this project's docs are not ready (state: not_set_up)"), message)
    }

    func testAProfileWithoutATreeSaysHowToAddOne() async throws {
        try await makeReady(module: nil)
        let message = await refusal()
        XCTAssertTrue(message.hasPrefix("docs_project_tree: this project has no Project tree."), message)
        XCTAssertTrue(message.contains(docs.appendingPathComponent("project.md").path), message)
    }

    func testThePagesWithTheirFeatures() async throws {
        _ = try TreeFixture.requireNode()
        try await makeReady()
        try fixture.write("features/billing/feature.md", "# Plans and Billing\n\n**Started**: 2026-02-01\n\nSee /account/billing and `/robots.txt`.\n", in: docs)

        let all = try await call()
        XCTAssertEqual(all["module"] as? String, "scripts/routes.mjs")
        XCTAssertEqual(all["total"] as? Int, 7)
        XCTAssertEqual(all["all_pages"] as? Int, 7)
        XCTAssertNil(all["truncated"])
        let entries = try XCTUnwrap(all["entry_points"] as? [[String: Any]])
        XCTAssertEqual(entries.map { $0["name"] as? String }, ["Manager", "Site"])
        XCTAssertEqual(entries.map { $0["pages"] as? Int }, [4, 3])
        XCTAssertEqual(entries[1]["host"] as? String, "every site's domain")
        let pages = try XCTUnwrap(all["pages"] as? [[String: Any]])
        XCTAssertEqual(pages.map { "\($0["entry"] ?? ""): \($0["path"] ?? "")" }, [
            "Manager: /", "Manager: /account/billing", "Manager: /sites", "Manager: /sites/[id]/pages",
            "Site: /[[...slug]]", "Site ▸ Files and endpoints: /api/health", "Site ▸ Files and endpoints: /robots.txt",
        ])
        XCTAssertEqual(pages[1]["file"] as? String, "app/account/billing/page.tsx")
        XCTAssertEqual(pages[1]["features"] as? [[String: String]], [["id": "billing", "title": "Plans and Billing"]])
        XCTAssertEqual(pages[6]["features"] as? [[String: String]], [["id": "billing", "title": "Plans and Billing"]])
        XCTAssertEqual(pages[0]["features"] as? [[String: String]], [])

        // q narrows by path, source file or feature; limit cuts with a note.
        let byFeature = try await call(["q": "plans"])
        XCTAssertEqual((byFeature["pages"] as? [[String: Any]])?.map { $0["path"] as? String }, ["/account/billing", "/robots.txt"])
        XCTAssertEqual(byFeature["total"] as? Int, 2)
        XCTAssertEqual(byFeature["all_pages"] as? Int, 7)
        let byFile = try await call(["q": "health.ts"])
        XCTAssertEqual((byFile["pages"] as? [[String: Any]])?.map { $0["path"] as? String }, ["/api/health"])
        let cut = try await call(["limit": 2])
        XCTAssertEqual((cut["pages"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(cut["truncated"] as? Bool, true)
        let none = try await call(["q": "no such page"])
        XCTAssertEqual(none["total"] as? Int, 0)
    }

    func testFailuresAreSaidInWords() async throws {
        try await makeReady()
        let noNode = await refusal(node: { nil })
        XCTAssertTrue(noNode.hasPrefix("docs_project_tree: Node.js was not found."), noNode)

        _ = try TreeFixture.requireNode()
        try fixture.write("scripts/routes.mjs", "export default async () => { throw new Error('routes file moved'); };\n")
        let thrown = await refusal()
        XCTAssertTrue(thrown.hasPrefix("docs_project_tree: The tree module failed. Error: routes file moved"), thrown)

        try FileManager.default.removeItem(at: fixture.repo.appendingPathComponent("scripts/routes.mjs"))
        let gone = await refusal()
        XCTAssertTrue(gone.contains("names `tree: scripts/routes.mjs`, but there is no such file"), gone)
    }
}
