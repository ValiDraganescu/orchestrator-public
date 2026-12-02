import Foundation
import XCTest
@testable import OrchestratorProjectDocs

/// A throwaway project for the Project tree: a main checkout with a docs folder in it (no git:
/// the loader needs none), a tree module, and a loader whose logs stay in the temp folder.
final class TreeFixture {
    let root: URL
    let checkout: URL
    let docs: URL
    let logs: URL

    /// A small module in the web app's contract: two entry points, a group that starts folded,
    /// a root page, routes given out of order. `host` of the first carries the cwd and `root`.
    static let module = """
    export default async function entries({ root, tree }) {
      const site = tree("Site", "every site's domain", [{ path: "/[[...slug]]", file: "cms/site.ts" }]);
      site.children.push({ ...tree("Files and endpoints", "", [
        { path: "/robots.txt", file: "cms/robots.ts" },
        { path: "/api/health", file: "cms/health.ts" },
      ]), group: true, collapsed: true });
      console.log("printed by the module");
      return [
        tree("Manager", process.cwd() + "|" + root, [
          { path: "/sites/[id]/pages", file: "app/sites/[id]/pages/page.tsx" },
          { path: "/", file: "app/page.tsx" },
          { path: "/sites", file: "app/sites/page.tsx" },
          { path: "/account/billing", file: "app/account/billing/page.tsx" },
        ]),
        site,
      ];
    }
    """

    init(_ test: XCTestCase) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("project-tree-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .resolvingSymlinksInPath()
        checkout = root.appendingPathComponent("project", isDirectory: true)
        docs = checkout.appendingPathComponent("project-docs", isDirectory: true)
        logs = root.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let root = self.root
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    func put(_ path: String, _ text: String, in folder: URL? = nil) -> URL {
        let url = (folder ?? checkout).appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    /// Writes the module and names it in the profile.
    func useModule(_ source: String = TreeFixture.module, at path: String = "scripts/routes.mjs") {
        put(path, source)
        put("project.md", "---\ntree: \(path)\n---\n# Project\n", in: docs)
    }

    func feature(_ id: String, title: String, started: String = "2026-01-01", files: [String: String] = [:]) {
        put("features/\(id)/feature.md", "# \(title)\n\n**Started**: \(started)\n", in: docs)
        for (name, text) in files { put("features/\(id)/\(name)", text, in: docs) }
    }

    func loader(timeout: TimeInterval = 30, node: (@Sendable () -> String?)? = nil) -> ProjectTreeLoader {
        ProjectTreeLoader(timeout: timeout, logDirectory: logs.path, node: node ?? { NodeLocator.locate() })
    }

    /// Real `node`, or the test is skipped with the reason.
    static func requireNode() throws -> String {
        guard let node = NodeLocator.locate() else {
            throw XCTSkip("node was not found on the login shell's PATH, in ~/.nvm or in the usual folders: the Project tree's runner cannot be tested on this machine")
        }
        return node
    }
}
