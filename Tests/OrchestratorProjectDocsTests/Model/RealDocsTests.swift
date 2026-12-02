import XCTest
@testable import OrchestratorProjectDocs

/// Opt-in: reads a real docs folder, never writes to it.
///
///     PROJECT_DOCS_REAL=/path/to/project/docs swift test --filter RealDocsTests
///
/// The numbers it prints are compared by hand with the Node app's
/// (`node .claude/skills/supervisor/app/kb.mjs check` in that project).
final class RealDocsTests: XCTestCase {
    private func realDocs() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["PROJECT_DOCS_REAL"], !path.isEmpty else {
            throw XCTSkip("Set PROJECT_DOCS_REAL to a docs folder to run this.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func text(_ url: URL) -> String {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func testEveryFeatureListsWithATitleAndItsTabs() throws {
        let docs = try realDocs()
        let catalog = FeatureCatalog(docs: docs)
        let features = catalog.list()
        let folders = try FileManager.default.contentsOfDirectory(at: catalog.featuresFolder, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !$0.lastPathComponent.hasPrefix(".") }
        XCTAssertEqual(features.count, folders.count)
        XCTAssertFalse(features.isEmpty)
        var threads = 0, screens = 0, comments = 0
        for feature in features {
            XCTAssertFalse(feature.title.isEmpty, feature.id)
            if FileManager.default.fileExists(atPath: feature.folder.appendingPathComponent("feature.md").path) {
                XCTAssertNotEqual(feature.title, feature.id, "\(feature.id): no # heading read from feature.md")
            }
            let tabs = try catalog.tabs(of: feature.id)
            XCTAssertEqual(tabs.prefix(7).map(\.id), ["info", "design", "how", "decisions", "security", "tasks", "issues"])
            screens += tabs[1].screens.count
            threads += try catalog.threads(of: feature.id).count
            comments += try CommentStore(docs: docs).list(feature: feature.id).count
        }
        let dated = features.filter { !$0.started.isEmpty }.map(\.started)
        XCTAssertEqual(dated, dated.sorted(by: >), "newest first")
        XCTAssertEqual(features.suffix(features.count - dated.count).map(\.started), Array(repeating: "", count: features.count - dated.count), "undated last")
        print("REAL features: \(features.count) (\(features.filter(\.isDone).count) done, \(features.count - dated.count) undated), \(screens) design screens, \(threads) feature threads, \(comments) comments")
    }

    func testCommentsFilesRoundTrip() throws {
        let docs = try realDocs()
        var files = 0
        for feature in FeatureCatalog(docs: docs).list() {
            let file = feature.folder.appendingPathComponent(FeatureCatalog.commentsFile)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let original = text(file)
            XCTAssertEqual(OrderedJSON.parse(original).map { $0.printed() + "\n" }, original, "\(feature.id)/comments.json does not print back as it is")
            files += 1
        }
        print("REAL comments files round-tripped: \(files)")
    }

    func testTheKnowledgeIndexEqualsTheCheckedInOneAndCheckIsClean() throws {
        let docs = try realDocs()
        let kb = KnowledgeBase(docs: docs)
        let documents = kb.documents()
        XCTAssertFalse(documents.isEmpty)
        XCTAssertEqual(kb.renderIndex(), text(kb.folder.appendingPathComponent(KnowledgeBase.indexFile)))
        let check = kb.check()
        for problem in check.problems { print("REAL kb error \(problem.line)") }
        for warning in check.warnings { print("REAL kb warn  \(warning.line)") }
        print("REAL knowledge: \(documents.count) documents, \(check.problems.count) problems, \(check.warnings.count) warnings, \(documents.reduce(0) { $0 + $1.links.count }) links")
        if let expected = ProcessInfo.processInfo.environment["PROJECT_DOCS_REAL_KB_PROBLEMS"].flatMap(Int.init) {
            XCTAssertEqual(check.problems.count, expected)
        }
        XCTAssertFalse(kb.search("deploy").isEmpty)
    }

    func testTheIssueRowCountMatchesTheTrackersFiles() throws {
        let docs = try realDocs()
        let tracker = IssueTracker(docs: docs)
        let snapshot = tracker.read()
        // Every table line that carries a bold id in its second cell is a row.
        let rowLine = Rx(#"^\|[^|]*\|\s*\*\*[^*]+\*\*"#, .anchorsMatchLines)
        XCTAssertEqual(snapshot.open.count, rowLine.all(text(tracker.folder.appendingPathComponent(IssueTracker.openFile))).count)
        XCTAssertEqual(snapshot.archive.count, rowLine.all(text(tracker.folder.appendingPathComponent(IssueTracker.archiveFile))).count)
        let rows = snapshot.open + snapshot.archive
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "ids are unique")
        let threads = tracker.threads()
        let threadIDs = Set(threads.map(\.id))
        let missing = rows.filter { !threadIDs.contains($0.id.lowercased()) }.map(\.id)
        print("REAL issues: \(snapshot.open.count) open, \(snapshot.archive.count) archived; severities \(IssueTracker.severities.map { "\($0) \(snapshot.openCount(severity: $0))" }.joined(separator: ", ")); \(tracker.tagGroups().map { "\($0.group) \($0.tags.count)" }.joined(separator: ", ")) tag values; \(threads.count) threads, \(threads.reduce(0) { $0 + $1.messages.count }) messages, \(missing.count) rows without a thread \(missing.prefix(5))")
        XCTAssertTrue(snapshot.open.allSatisfy { !$0.title.isEmpty && !$0.state.isEmpty })
    }
}
