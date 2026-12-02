import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorProjectDocs

/// What the page shows for a filter, the store's cache, and `docs_project_tree`.
@MainActor
final class ProjectTreeListingStoreTests: XCTestCase {
    private func sample() -> ProjectTree {
        let billing = ProjectTreeFeature(id: "billing", title: "Plans and Billing")
        func page(_ group: String, _ path: String, _ file: String, _ features: [ProjectTreeFeature] = []) -> ProjectTreeRoute {
            ProjectTreeRoute(id: "\(group)\u{1F}\(path)", path: path, file: file, features: features)
        }
        return ProjectTree(module: "scripts/routes.mjs", entries: [
            ProjectTreeGroup(id: "Manager", name: "Manager", host: "manager.example", pages: [
                page("Manager", "/", "app/page.tsx"),
                page("Manager", "/account/billing", "app/account/billing/page.tsx", [billing]),
                page("Manager", "/sites", "app/sites/page.tsx"),
            ]),
            ProjectTreeGroup(id: "Site", name: "Site", pages: [page("Site", "/[[...slug]]", "cms/site.ts")], groups: [
                ProjectTreeGroup(id: "Site/Files", name: "Files", startsCollapsed: true, pages: [
                    page("Site/Files", "/robots.txt", "cms/robots.ts"),
                    page("Site/Files", "/sitemap.xml", "cms/sitemap.ts", [billing]),
                ]),
            ]),
        ])
    }

    private func labels(_ listing: ProjectTreeListing) -> [String] {
        listing.rows.map { row in
            switch row {
            case .group(let group): return "\(String(repeating: "  ", count: group.depth))\(group.isOpen ? "v" : ">") \(group.name) \(group.shown)/\(group.total)"
            case .page(let page): return "\(String(repeating: "  ", count: page.depth))  \(page.page.path)"
            }
        }
    }

    // MARK: Listing

    func testGroupsOpenByDefaultUnlessTheModuleFoldsThem() {
        let listing = ProjectTreeListing.make(sample())
        XCTAssertEqual(labels(listing), [
            "v Manager 3/3", "  /", "  /account/billing", "  /sites",
            "v Site 3/3", "  /[[...slug]]", "  > Files 2/2",
        ])
        XCTAssertEqual([listing.entryPoints, listing.shownPages, listing.totalPages], [2, 6, 6])
    }

    func testTogglingAGroupFlipsItsDefault() {
        let tree = sample()
        XCTAssertEqual(labels(ProjectTreeListing.make(tree, toggled: ["Manager", "Site/Files"])), [
            "> Manager 3/3",
            "v Site 3/3", "  /[[...slug]]", "  v Files 2/2", "    /robots.txt", "    /sitemap.xml",
        ])
        // Folding an entry point hides the groups inside it too.
        XCTAssertEqual(labels(ProjectTreeListing.make(tree, toggled: ["Site"])).suffix(1), ["> Site 3/3"])
        XCTAssertEqual(ProjectTreeListing.toggledGroups(tree, allOpen: true), ["Site/Files"])
        XCTAssertEqual(ProjectTreeListing.toggledGroups(tree, allOpen: false), ["Manager", "Site"])
        XCTAssertEqual(labels(ProjectTreeListing.make(tree, toggled: ProjectTreeListing.toggledGroups(tree, allOpen: false))),
                       ["> Manager 3/3", "> Site 3/3"])
    }

    func testAFilterShowsOnlyTheHitsWithTheirGroupsOpen() {
        let tree = sample()
        // By path; a folded group with a hit opens, groups without one go.
        XCTAssertEqual(labels(ProjectTreeListing.make(tree, query: " ROBOTS ", toggled: ["Site"])),
                       ["v Site 1/3", "  v Files 1/2", "    /robots.txt"])
        // By a feature's id or title.
        let byFeature = ProjectTreeListing.make(tree, query: "plans and")
        XCTAssertEqual(labels(byFeature), ["v Manager 1/3", "  /account/billing", "v Site 1/3", "  v Files 1/2", "    /sitemap.xml"])
        XCTAssertEqual([byFeature.shownPages, byFeature.totalPages], [2, 6])
        XCTAssertEqual(ProjectTreeListing.make(tree, query: "billing").shownPages, 2)
        // By source file.
        XCTAssertEqual(labels(ProjectTreeListing.make(tree, query: "site.ts")), ["v Site 1/3", "  /[[...slug]]"])
        XCTAssertEqual(ProjectTreeListing.make(tree, query: "nothing like it").rows, [])
        XCTAssertTrue(ProjectTreeListing.isUnfiltered("  \n"))
    }

    func testEveryPageWithItsGroup() {
        let pages = ProjectTreeListing.pages(sample())
        XCTAssertEqual(pages.map { "\($0.group): \($0.page.path)" }, [
            "Manager: /", "Manager: /account/billing", "Manager: /sites",
            "Site: /[[...slug]]", "Site ▸ Files: /robots.txt", "Site ▸ Files: /sitemap.xml",
        ])
        XCTAssertEqual(ProjectTreeListing.pages(sample(), query: "xml").map(\.page.path), ["/sitemap.xml"])
    }

    // MARK: Store

    /// Counts the reads: the store asks the loader for `node` once per run.
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    func testTheStoreReadsOnceAndAgainOnlyWhenSomethingMoved() async throws {
        let node = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        let runs = Runs()
        let store = ProjectTreeStore(loader: fixture.loader(node: { runs.add(); return node }))
        let project = DocsProject(id: UUID(), mainCheckout: fixture.checkout)

        // No module named: nothing runs, and the Library has no row.
        await store.noteProfile(projectID: project.id, docs: fixture.docs)
        XCTAssertFalse(store.hasModule(project.id))
        await store.load(project, docs: fixture.docs, revision: 1)
        XCTAssertEqual(store.contents[project.id], .noModule)
        XCTAssertEqual(runs.count, 0)

        // The profile names one (the docs changed: a new revision).
        fixture.useModule()
        await store.noteProfile(projectID: project.id, docs: fixture.docs)
        XCTAssertTrue(store.hasModule(project.id))
        XCTAssertEqual(store.modules[project.id], "scripts/routes.mjs")
        await store.load(project, docs: fixture.docs, revision: 2)
        guard case .tree(let tree) = store.contents[project.id] else { return XCTFail("\(String(describing: store.contents[project.id]))") }
        XCTAssertEqual(tree.pageCount, 7)
        XCTAssertEqual(runs.count, 1)
        XCTAssertNotNil(store.loadedAt[project.id])
        XCTAssertFalse(store.loading.contains(project.id))

        // The page shown again: the same revision and module, no run.
        await store.load(project, docs: fixture.docs, revision: 2)
        XCTAssertEqual(runs.count, 1)

        // A docs change (a feature now mentions a page).
        fixture.feature("billing", title: "Billing", files: ["tasks.md": "On /account/billing."])
        await store.load(project, docs: fixture.docs, revision: 3)
        XCTAssertEqual(runs.count, 2)
        guard case .tree(let tagged) = store.contents[project.id] else { return XCTFail() }
        XCTAssertEqual(tagged.entries[0].pages.first { $0.path == "/account/billing" }?.features.map(\.id), ["billing"])

        // The module file changed.
        let module = fixture.put("scripts/routes.mjs", "export default async ({ tree }) => [tree('Only', '', [{ path: '/one', file: 'one.ts' }])];\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: module.path)
        await store.load(project, docs: fixture.docs, revision: 3)
        XCTAssertEqual(runs.count, 3)
        guard case .tree(let changed) = store.contents[project.id] else { return XCTFail() }
        XCTAssertEqual(changed.entries.map(\.name), ["Only"])

        // Reload: the code moved, which nothing watches.
        await store.load(project, docs: fixture.docs, revision: 3, force: true)
        XCTAssertEqual(runs.count, 4)

        // A failure is content too, and the next good read replaces it.
        fixture.put("scripts/routes.mjs", "export default async () => { throw new Error('broken'); };\n")
        await store.load(project, docs: fixture.docs, revision: 3, force: true)
        guard case .failed(.moduleFailed(let message, _)) = store.contents[project.id] else { return XCTFail() }
        XCTAssertEqual(message, "Error: broken")

        // The profile drops the module.
        fixture.put("project.md", "# Project\n", in: fixture.docs)
        await store.load(project, docs: fixture.docs, revision: 4)
        XCTAssertEqual(store.contents[project.id], .noModule)
        XCTAssertFalse(store.hasModule(project.id))

        store.forget(project.id)
        XCTAssertNil(store.contents[project.id])
    }

    func testNoNodeIsAStateNotACrash() async {
        let fixture = TreeFixture(self)
        fixture.useModule()
        let store = ProjectTreeStore(loader: fixture.loader(node: { nil }))
        let project = DocsProject(id: UUID(), mainCheckout: fixture.checkout)
        await store.load(project, docs: fixture.docs, revision: 1)
        XCTAssertEqual(store.contents[project.id], .failed(.nodeMissing))
        XCTAssertTrue(store.hasModule(project.id), "the Library still lists the page, which says what is missing")
    }
}
