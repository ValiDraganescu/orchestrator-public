import XCTest
@testable import OrchestratorProjectDocs

/// The runner against a small module in a temp folder, with real `node`, and each way a read
/// can fail.
final class ProjectTreeLoaderTests: XCTestCase {
    // MARK: A module that works

    func testReadsTheModulesPagesByEntryPoint() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule()
        let loaded = try await fixture.loader().load(mainCheckout: fixture.checkout, docs: fixture.docs)
        let tree = try XCTUnwrap(loaded)

        XCTAssertEqual(tree.module, "scripts/routes.mjs")
        XCTAssertEqual(tree.entries.map(\.name), ["Manager", "Site"])
        XCTAssertEqual(tree.pageCount, 7)
        let manager = tree.entries[0]
        // The entry point's own page first, then the routes sorted by path; `/sites/[id]` is no page.
        XCTAssertEqual(manager.pages.map(\.path), ["/", "/account/billing", "/sites", "/sites/[id]/pages"])
        XCTAssertEqual(manager.pages.map(\.file), ["app/page.tsx", "app/account/billing/page.tsx", "app/sites/page.tsx", "app/sites/[id]/pages/page.tsx"])
        XCTAssertFalse(manager.startsCollapsed)
        // The module ran in the main checkout and was handed it as `root`.
        let places = manager.host.components(separatedBy: "|")
        XCTAssertEqual(places.last, fixture.checkout.path, "root")
        // The cwd is the same folder as the kernel names it (/private/var/… for /var/…).
        XCTAssertTrue(places.first?.hasSuffix(fixture.checkout.path) ?? false, "cwd: \(manager.host)")

        let site = tree.entries[1]
        XCTAssertEqual(site.host, "every site's domain")
        XCTAssertEqual(site.pages.map(\.path), ["/[[...slug]]"])
        XCTAssertEqual(site.groups.map(\.name), ["Files and endpoints"])
        XCTAssertTrue(site.groups[0].startsCollapsed)
        XCTAssertEqual(site.groups[0].pages.map(\.path), ["/api/health", "/robots.txt"])
        XCTAssertEqual(site.groups[0].id, "Site/Files and endpoints")
        XCTAssertEqual(Set(tree.allGroups.flatMap(\.pages).map(\.id)).count, 7, "page ids are unique")

        // A run that worked leaves neither its log nor its answer behind.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: fixture.logs.path)) ?? []
        XCTAssertEqual(left, [], "\(left)")
    }

    func testPagesCarryTheFeaturesThatMentionThem() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule()
        fixture.feature("billing", title: "Billing", started: "2026-03-01", files: [
            "decisions.md": "The plan is picked on `/account/billing`.",
            "design/01-plan.html": "<a href=\"/sites\">Sites</a>",
        ])
        fixture.feature("pages-list", title: "Pages list", started: "2026-02-01", files: [
            "how-it-works.html": "<code>/sites/[id]/pages</code> and /sites/new",
        ])
        let loaded = try await fixture.loader().load(mainCheckout: fixture.checkout, docs: fixture.docs)
        let manager = try XCTUnwrap(loaded?.entries.first)
        let features = manager.pages.map { [$0.path: $0.features.map(\.id)] }
        XCTAssertEqual(features, [
            ["/": []],
            ["/account/billing": ["billing"]],
            ["/sites": ["billing"]],
            ["/sites/[id]/pages": ["pages-list"]],
        ])
        XCTAssertEqual(manager.pages[1].features.first?.title, "Billing")
    }

    // MARK: No module, and each failure

    func testAProfileWithoutATreeHasNoTree() async throws {
        let fixture = TreeFixture(self)
        let none = try await fixture.loader().load(mainCheckout: fixture.checkout, docs: fixture.docs)
        XCTAssertNil(none, "no project.md")
        fixture.put("project.md", "---\ntokens: design/tokens.css\n---\n", in: fixture.docs)
        let still = try await fixture.loader().load(mainCheckout: fixture.checkout, docs: fixture.docs)
        XCTAssertNil(still, "a profile without `tree`")
    }

    func testAModuleThatIsNotThere() async {
        let fixture = TreeFixture(self)
        fixture.put("project.md", "---\ntree: scripts/gone.mjs\n---\n", in: fixture.docs)
        let error = await failure(fixture.loader(node: { "/usr/bin/true" }), fixture)
        XCTAssertEqual(error, .moduleMissing("scripts/gone.mjs"))
        XCTAssertTrue(error?.errorDescription?.contains("tree: scripts/gone.mjs") ?? false)
    }

    func testNoNode() async {
        let fixture = TreeFixture(self)
        fixture.useModule()
        let error = await failure(fixture.loader(node: { nil }), fixture)
        XCTAssertEqual(error, .nodeMissing)
    }

    func testANodeThatCannotBeStarted() async {
        let fixture = TreeFixture(self)
        fixture.useModule()
        let error = await failure(fixture.loader(node: { "/nonexistent/bin/node" }), fixture)
        guard case .launchFailed(let why) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(why.contains("/nonexistent/bin/node"), why)
    }

    func testAModuleThatThrowsShowsItsMessage() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("""
        export default async function entries() {
          throw new Error("app-routes.ts moved: no ADMIN_PAGE_PATHS");
        }
        """)
        let error = await failure(fixture.loader(), fixture)
        guard case .moduleFailed(let message, let detail) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(message, "Error: app-routes.ts moved: no ADMIN_PAGE_PATHS")
        XCTAssertTrue(detail.contains("routes.mjs"), "the stack names the module: \(detail)")
        XCTAssertFalse(detail.contains("app-routes.ts moved"), "the message is not repeated: \(detail)")
        XCTAssertFalse(detail.contains("project-tree-runner") || detail.contains("node:internal"), "only the module's frames: \(detail)")
        // A failure's log stays for the operator.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: fixture.logs.path)) ?? []
        XCTAssertEqual(left.filter { $0.hasSuffix(".log") }.count, 1, "\(left)")
        XCTAssertEqual(left.filter { $0.hasSuffix(".json") }.count, 0, "\(left)")
    }

    func testAModuleWithASyntaxError() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("export default async function entries( {\n  return [;\n}\n")
        let error = await failure(fixture.loader(), fixture)
        guard case .moduleFailed(let message, _) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.hasPrefix("SyntaxError"), message)
    }

    func testAModuleWithoutADefaultExport() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("export const entries = [];\n")
        let error = await failure(fixture.loader(), fixture)
        guard case .moduleFailed(let message, _) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("no default export"), message)
    }

    func testAModuleThatReturnsSomethingElse() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("export default async () => ({ Manager: [] });\n")
        let notArray = await failure(fixture.loader(), fixture)
        guard case .moduleFailed(let message, _) = notArray else { return XCTFail("\(String(describing: notArray))") }
        XCTAssertTrue(message.contains("must return an array of entries"), message)

        // An array, but not of trees: the JSON does not decode.
        fixture.useModule("export default async () => [42, 'Manager'];\n")
        let notTrees = await failure(fixture.loader(), fixture)
        guard case .badOutput(let why) = notTrees else { return XCTFail("\(String(describing: notTrees))") }
        XCTAssertTrue(why.contains("not a tree of entries"), why)
    }

    func testAModuleThatNeverFinishesIsStopped() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("export default async () => { await new Promise((done) => setTimeout(done, 60000)); return []; };\n")
        let started = Date()
        let error = await failure(fixture.loader(timeout: 1.5), fixture)
        XCTAssertEqual(error, .timedOut(seconds: 2))
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    func testAModuleThatExitsOnItsOwn() async throws {
        _ = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        fixture.useModule("console.error('cannot read the routes'); process.exit(3);\n")
        let error = await failure(fixture.loader(), fixture)
        guard case .moduleFailed(let message, let detail) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("status 3"), message)
        XCTAssertTrue(detail.contains("cannot read the routes"), detail)
    }

    private func failure(_ loader: ProjectTreeLoader, _ fixture: TreeFixture) async -> ProjectTreeError? {
        do {
            let tree = try await loader.load(mainCheckout: fixture.checkout, docs: fixture.docs)
            XCTFail("the read should have failed: \(String(describing: tree))")
            return nil
        } catch let error as ProjectTreeError {
            return error
        } catch {
            XCTFail("unexpected \(error)")
            return nil
        }
    }

    // MARK: The model

    func testAModuleThatBuildsItsOwnNodesIsRead() throws {
        // No `tree()` helper: missing children, a page listed twice, two entry points of one name.
        let json = """
        [{"name": "App", "children": [{"path": "/a", "page": true, "file": ""}, {"path": "/a", "page": true, "file": "x.ts"},
                                       {"seg": "b", "path": "/b", "children": [{"path": "/b/c", "page": true}]}]},
         {"name": "App", "page": true, "file": "root.ts"}]
        """
        let nodes = try JSONDecoder().decode([ProjectTreeNode].self, from: Data(json.utf8))
        let tree = ProjectTree.make(module: "m.mjs", nodes: nodes)
        XCTAssertEqual(tree.entries.map(\.id), ["App", "App (2)"])
        XCTAssertEqual(tree.entries[0].pages.map(\.path), ["/a", "/b/c"])
        XCTAssertNil(tree.entries[0].pages[0].file)
        XCTAssertEqual(tree.entries[1].pages.map(\.path), ["/"])
        XCTAssertEqual(tree.entries[1].pages[0].file, "root.ts")
    }

    // MARK: A real project (opt-in, read-only)

    /// Reads a real project's tree and writes one line per page (`group | path | file | features`),
    /// to compare with what the supervisor web app returned for the same project:
    ///
    ///     ORC_TREE_REAL_CHECKOUT=<main checkout> ORC_TREE_REAL_DOCS=<its docs folder> \
    ///     ORC_TREE_REAL_OUT=<file to write> swift test --filter testARealProject
    ///
    /// Nothing is written in the project.
    func testARealProject() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let checkout = environment["ORC_TREE_REAL_CHECKOUT"], let docs = environment["ORC_TREE_REAL_DOCS"],
              let out = environment["ORC_TREE_REAL_OUT"] else {
            throw XCTSkip("set ORC_TREE_REAL_CHECKOUT, ORC_TREE_REAL_DOCS and ORC_TREE_REAL_OUT")
        }
        _ = try TreeFixture.requireNode()
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("project-tree-real-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: logs) }
        let started = Date()
        let loaded = try await ProjectTreeLoader(logDirectory: logs.path)
            .load(mainCheckout: URL(fileURLWithPath: checkout, isDirectory: true), docs: URL(fileURLWithPath: docs, isDirectory: true))
        let tree = try XCTUnwrap(loaded, "the profile names a tree module")
        let pages = ProjectTreeListing.pages(tree)
        let lines = pages.map { group, page in
            [group, page.path, page.file ?? "", page.features.map { "\($0.id)=\($0.title)" }.joined(separator: ",")].joined(separator: " | ")
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("project-tree real: \(tree.entries.count) entry points \(tree.entries.map { "\($0.name)=\($0.pageCount)" }), "
            + "\(tree.pageCount) pages, \(pages.filter { !$0.page.features.isEmpty }.count) with features, "
            + String(format: "%.2fs", Date().timeIntervalSince(started)))
    }

    // MARK: Finding node

    func testNodeIsFoundOnTheLoginPathThenInNvmThenInTheUsualFolders() throws {
        let fixture = TreeFixture(self)
        func executable(_ path: String) -> String {
            let file = fixture.put(path, "#!/bin/sh\n", in: fixture.root)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file.path
        }
        let home = fixture.root.appendingPathComponent("home").path
        func find(login: String?, known: [String] = [], path: String = "") -> String? {
            NodeLocator.find(loginPATH: login, home: home, environment: ["PATH": path], wellKnown: known)
        }
        XCTAssertNil(find(login: nil), "nothing anywhere")

        let usual = executable("usr/bin/node")
        let onPath = executable("opt/bin/node")
        XCTAssertEqual(find(login: nil, known: [fixture.root.appendingPathComponent("usr/bin").path]), usual)
        XCTAssertEqual(find(login: nil, path: "/nowhere:" + fixture.root.appendingPathComponent("opt/bin").path), onPath)

        // nvm: the alias's version, by prefix; an alias by name is the newest installed.
        let v20 = executable("home/.nvm/versions/node/v20.11.1/bin/node")
        let v24 = executable("home/.nvm/versions/node/v24.3.0/bin/node")
        _ = executable("home/.nvm/versions/node/v9.0.0/bin/node")
        XCTAssertEqual(find(login: nil, known: [fixture.root.appendingPathComponent("usr/bin").path]), v24, "nvm before the usual folders")
        fixture.put("home/.nvm/alias/default", "20\n", in: fixture.root)
        XCTAssertEqual(find(login: nil), v20)
        fixture.put("home/.nvm/alias/default", "v24.3.0\n", in: fixture.root)
        XCTAssertEqual(find(login: nil), v24)
        fixture.put("home/.nvm/alias/default", "lts/*\n", in: fixture.root)
        XCTAssertEqual(find(login: nil), v24)
        fixture.put("home/.nvm/alias/default", "18\n", in: fixture.root)
        XCTAssertEqual(find(login: nil), v24, "a version that is not installed")

        // The login shell's PATH wins over all of it.
        let login = executable("login/bin/node")
        XCTAssertEqual(find(login: "/nowhere:" + fixture.root.appendingPathComponent("login/bin").path), login)
    }

    func testTheRunnerIsInTheBundle() throws {
        let runner = try XCTUnwrap(ProjectTreeLoader.runner)
        let text = try String(contentsOf: runner, encoding: .utf8)
        XCTAssertTrue(text.contains("export function tree(name, host, routes)"))
    }
}
