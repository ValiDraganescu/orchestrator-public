import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at Library ▸ Project tree: the real page in a window that is never on
/// screen, with a real project's pages and features, and each of its empty states.
///
/// Opt-in. The project is only read: the page runs in a throwaway repository whose tree module
/// calls the real one with the real checkout as `root`, and whose features are a COPY.
///
///     ORC_TREE_SHOTS_CHECKOUT=<a main checkout whose docs profile names a tree module> \
///     ORC_TREE_SHOTS_DOCS=<its docs folder> ORC_DOCS_SHOTS_OUT=<folder for the PNGs> \
///     ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest swift test --filter ProjectTreeRenderCheck
@MainActor
final class ProjectTreeRenderCheck: XCTestCase {
    private static let looks: [(suffix: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    func testRendersTheProjectTree() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["ORC_DOCS_SHOTS_OUT"], let checkout = environment["ORC_TREE_SHOTS_CHECKOUT"],
              let source = environment["ORC_TREE_SHOTS_DOCS"] else {
            throw XCTSkip("set ORC_DOCS_SHOTS_OUT, ORC_TREE_SHOTS_CHECKOUT and ORC_TREE_SHOTS_DOCS")
        }
        guard let node = NodeLocator.locate() else { throw XCTSkip("node was not found") }
        let realModule = try XCTUnwrap(DocsProfile.load(docs: URL(fileURLWithPath: source)).tree, "the profile names a tree module")
        let files = FileManager.default
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = files.temporaryDirectory.appendingPathComponent("orc-tree-render-\(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: scratch) }
        let repo = scratch.appendingPathComponent("project")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        for arguments in [["init", "-q", "-b", "main"], ["-c", "user.name=check", "-c", "user.email=check@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"]] {
            try Self.git(arguments, in: repo.path)
        }
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), commitsAutomatically: false,
                                     refreshesOnActivate: false)
        let project = RootProject(cwd: repo.path, customTitle: "tree", defaultBranch: "main")
        project.refreshIsGitRepo()
        await store.setUp(DocsProject(project))
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: project.id), "set up leaves the docs ready")

        // The real features, copied; the real module, called from a module of our own.
        let features = docs.appendingPathComponent("features")
        try? files.removeItem(at: features)
        try files.copyItem(at: URL(fileURLWithPath: source).appendingPathComponent("features"), to: features)
        let profile = docs.appendingPathComponent(DocsProfile.fileName)
        let module = repo.appendingPathComponent("scripts/project-routes.mjs")
        try files.createDirectory(at: module.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ text: String, to file: URL) throws { try text.write(to: file, atomically: true, encoding: .utf8) }
        let working = """
        import real from \(Self.literal(URL(fileURLWithPath: checkout).appendingPathComponent(realModule).path));
        export default ({ tree }) => real({ root: \(Self.literal(checkout)), tree });

        """
        try write(working, to: module)
        try write("---\ntree: scripts/project-routes.mjs\n---\n# Project\n", to: profile)

        let logs = scratch.appendingPathComponent("tree-logs").path
        let trees = ProjectTreeStore(loader: ProjectTreeLoader(logDirectory: logs, node: { node }))
        let navigation = store.navigation(for: project.id)
        let model = HarnessModel(page: .tree)
        func show(_ trees: ProjectTreeStore, size: NSSize = Stage.size) {
            stage.show(HarnessRoot(project: project, model: model).environmentObject(store).environmentObject(trees), size: size)
        }
        func content(_ trees: ProjectTreeStore) -> ProjectTreeStore.Content? { trees.contents[project.id] }
        /// Reads again and waits for the read that started after the change.
        func reload(_ trees: ProjectTreeStore) async {
            let before = trees.loadedAt[project.id]
            await trees.load(DocsProject(project), docs: docs, revision: store.revision(of: project.id), force: true)
            await stage.wait("the tree was read again") { trees.loadedAt[project.id] != before && !trees.loading.contains(project.id) }
            await stage.settle()
        }
        show(trees)
        await stage.wait("the docs are ready") { store.docs(of: project.id) != nil }
        await stage.wait("the tree is read") { if case .tree = content(trees) { return true } else { return false } }
        guard case .tree(let tree) = content(trees) else { return XCTFail("no tree") }
        stage.note("tree: \(tree.entries.count) entry points \(tree.entries.map { "\($0.name)=\($0.pageCount)" }), \(tree.pageCount) pages, "
            + "\(ProjectTreeListing.pages(tree).filter { !$0.page.features.isEmpty }.count) with features")
        XCTAssertGreaterThan(tree.pageCount, 0)

        // MARK: The page, as it opens

        await stage.settle()
        for look in Self.looks { await stage.shot("t1-project-tree-\(look.suffix)", appearance: look.appearance) }

        // MARK: A page with feature chips, picked

        let pages = ProjectTreeListing.pages(tree)
        let rich = try XCTUnwrap(pages.max { $0.page.features.count < $1.page.features.count }, "a page")
        XCTAssertFalse(rich.page.features.isEmpty, "some page is mentioned by a feature")
        navigation.treePageID = rich.page.id
        // Its group starts folded when the module says so: unfold everything. The list opens on the picked row.
        navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: true)
        show(trees)
        await stage.settle()
        stage.note("picked \(rich.group) \(rich.page.path): \(rich.page.features.count) features (\(rich.page.features.map(\.id).joined(separator: ", ")))")
        for look in Self.looks { await stage.shot("t2-picked-page-with-features-\(look.suffix)", appearance: look.appearance) }

        // A chip leads to Library ▸ Features on that feature.
        let chip = try XCTUnwrap(rich.page.features.first)
        let link = DocsLink(projectID: project.id, path: "\(store.folder(of: project.id))/features/\(chip.id)")
        XCTAssertEqual(ProjectDocsLinks.route(link, store: store), .features)
        XCTAssertEqual(navigation.featureID, chip.id, "a feature chip opens that feature")
        navigation.treePageID = nil
        navigation.toggledTreeGroups = []

        // MARK: Filtered

        let query = chip.id
        navigation.treeQuery = query
        await stage.settle()
        let filtered = ProjectTreeListing.make(tree, query: query)
        XCTAssertGreaterThan(filtered.shownPages, 0)
        XCTAssertLessThan(filtered.shownPages, filtered.totalPages)
        stage.note("filter \"\(query)\": \(filtered.shownPages) of \(filtered.totalPages) pages")
        for look in Self.looks { await stage.shot("t3-filtered-by-feature-\(look.suffix)", appearance: look.appearance) }
        navigation.treeQuery = "no page is called this"
        await stage.settle()
        await stage.shot("t4-filter-without-a-hit-light", appearance: .aqua)
        navigation.treeQuery = ""

        // MARK: Folded, and everything unfolded

        navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: false)
        await stage.settle()
        for look in Self.looks { await stage.shot("t5-every-group-folded-\(look.suffix)", appearance: look.appearance) }
        navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: true)
        await stage.settle()
        await stage.shot("t6-every-group-unfolded-light", appearance: .aqua)
        navigation.toggledTreeGroups = []

        // MARK: 900pt, and the pane a 900pt window leaves beside the sidebar

        for (name, width) in [("900", CGFloat(900)), ("640-pane", CGFloat(640))] {
            show(trees, size: NSSize(width: width, height: 700))
            await stage.settle()
            for look in Self.looks { await stage.shot("w\(name)-project-tree-\(look.suffix)", appearance: look.appearance) }
            navigation.treePageID = rich.page.id
            navigation.toggledTreeGroups = ProjectTreeListing.toggledGroups(tree, allOpen: true)
            show(trees, size: NSSize(width: width, height: 700))
            await stage.settle()
            for look in Self.looks { await stage.shot("w\(name)-picked-page-\(look.suffix)", appearance: look.appearance) }
            navigation.treePageID = nil
            navigation.toggledTreeGroups = []
            navigation.treeQuery = query
            await stage.settle()
            await stage.shot("w\(name)-filtered-light", appearance: .aqua)
            navigation.treeQuery = ""
        }

        // MARK: The empty states

        // The module throws: its message and where.
        show(trees)
        try write("export default async function entries() {\n  throw new Error(\"CMS/src/admin-loaders/app-routes.ts has no ADMIN_PAGE_PATHS\");\n}\n", to: module)
        await reload(trees)
        guard case .failed(.moduleFailed) = content(trees) else { return XCTFail("\(String(describing: content(trees)))") }
        for look in Self.looks { await stage.shot("e1-module-error-\(look.suffix)", appearance: look.appearance) }
        show(trees, size: NSSize(width: 640, height: 700))
        await stage.settle()
        await stage.shot("e1-module-error-640-pane-light", appearance: .aqua)
        show(trees)

        // The module returns something that is not a tree.
        try write("export default async () => [\"Manager\", \"Site\"];\n", to: module)
        await reload(trees)
        guard case .failed(.badOutput) = content(trees) else { return XCTFail("\(String(describing: content(trees)))") }
        await stage.shot("e2-not-a-tree-light", appearance: .aqua)

        // The module never finishes.
        let impatient = ProjectTreeStore(loader: ProjectTreeLoader(timeout: 1, logDirectory: logs, node: { node }))
        try write("export default async () => { await new Promise((done) => setTimeout(done, 60000)); return []; };\n", to: module)
        show(impatient)
        await stage.wait("the slow module was stopped") { if case .failed(.timedOut) = content(impatient) { return true } else { return false } }
        await stage.settle()
        await stage.shot("e3-timed-out-light", appearance: .aqua)

        // The profile names a file that is not there.
        try files.removeItem(at: module)
        show(trees)
        await reload(trees)
        XCTAssertEqual(content(trees), .failed(.moduleMissing("scripts/project-routes.mjs")))
        for look in Self.looks { await stage.shot("e4-module-missing-\(look.suffix)", appearance: look.appearance) }

        // No node on this machine.
        try write(working, to: module)
        let nodeless = ProjectTreeStore(loader: ProjectTreeLoader(logDirectory: logs, node: { nil }))
        show(nodeless)
        await stage.wait("no node is a state") { content(nodeless) == .failed(.nodeMissing) }
        await stage.settle()
        for look in Self.looks { await stage.shot("e5-node-missing-\(look.suffix)", appearance: look.appearance) }

        // The profile names no module: how to add one.
        try write("---\ntokens: shared/design/tokens.css\n---\n# Project\n", to: profile)
        show(trees)
        await reload(trees)
        XCTAssertEqual(content(trees), .noModule)
        XCTAssertFalse(trees.hasModule(project.id), "the Library drops the row")
        for look in Self.looks { await stage.shot("e6-no-tree-in-the-profile-\(look.suffix)", appearance: look.appearance) }
        show(trees, size: NSSize(width: 640, height: 700))
        await stage.settle()
        await stage.shot("e6-no-tree-in-the-profile-640-pane-light", appearance: .aqua)
    }

    /// A JavaScript string literal.
    private static func literal(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    @discardableResult
    private static func git(_ arguments: [String], in directory: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: DocsGit.locateGit() ?? "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 { throw NSError(domain: "git", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: output]) }
        return output
    }
}
