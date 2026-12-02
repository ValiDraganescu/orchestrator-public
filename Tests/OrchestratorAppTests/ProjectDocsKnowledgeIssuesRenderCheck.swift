import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at Library ▸ Knowledge and Library ▸ Issues: the real pages in a window that
/// is never on screen, against a throwaway repository whose docs are a COPY of a docs folder.
///
/// Opt-in:
///
///     ORC_DOCS_SHOTS_DOCS=<a docs folder with knowledge/, issues/ and features/; only read> \
///     ORC_DOCS_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter ProjectDocsKnowledgeIssuesRenderCheck
@MainActor
final class ProjectDocsKnowledgeIssuesRenderCheck: XCTestCase {
    private static let looks: [(suffix: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    func testRendersKnowledgeAndIssues() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["ORC_DOCS_SHOTS_OUT"], let source = environment["ORC_DOCS_SHOTS_DOCS"] else {
            throw XCTSkip("set ORC_DOCS_SHOTS_OUT and ORC_DOCS_SHOTS_DOCS")
        }
        let files = FileManager.default
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }
        let scratch = files.temporaryDirectory.appendingPathComponent("orc-docs-kb-issues-\(UUID().uuidString.prefix(8))")
        let repo = scratch.appendingPathComponent("project")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        for arguments in [["init", "-q", "-b", "main"], ["-c", "user.name=check", "-c", "user.email=check@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"]] {
            try Self.git(arguments, in: repo.path)
        }
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), commitsAutomatically: false,
                                     refreshesOnActivate: false)
        let project = RootProject(cwd: repo.path, customTitle: "docs", defaultBranch: "main")
        project.refreshIsGitRepo()
        await store.setUp(DocsProject(project))
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        let docs = try XCTUnwrap(store.docs(of: project.id), "set up leaves the docs ready")

        // The copy: the knowledge base, the tracker and the features (the documents link into them).
        for folder in ["knowledge", "issues", "features"] {
            let target = docs.appendingPathComponent(folder)
            try? files.removeItem(at: target)
            try files.copyItem(at: URL(fileURLWithPath: source).appendingPathComponent(folder), to: target)
        }
        let base = KnowledgeBase(docs: docs)
        let document = try XCTUnwrap(base.documents().filter { $0.linkedFrom.count >= 2 && !$0.linksTo.isEmpty && !$0.title.isEmpty }
            .min { $0.body.count < $1.body.count }, "a document other documents link to")
        // A link to a document that isn't there, right under the title.
        let file = base.folder.appendingPathComponent(document.slug + ".md")
        var lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        let title = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("# ") })
        lines.insert(contentsOf: ["", "See also [the page that was never written](never-written.md) and [a moved file](../features/gone/feature.md).", ""],
                     at: title + 1)
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        try base.writeIndex()

        let navigation = store.navigation(for: project.id)
        let model = HarnessModel(page: .knowledge)
        let root = HarnessRoot(project: project, model: model).environmentObject(store)
        stage.show(root)
        await stage.wait("the docs are ready") { store.docs(of: project.id) != nil }
        await stage.pause(1.5) // the folder watcher has seen the copy

        // MARK: Knowledge

        let snapshot = KnowledgeSnapshot.load(docs: docs)
        let area = KnowledgeSnapshot.area(of: document)
        navigation.collapsedKnowledgeAreas = Set(snapshot.areas.map(\.name)).subtracting([area])
        navigation.knowledgeSlug = document.slug
        await stage.settle()
        await stage.waitJS("the document's page is in", "!!document.querySelector('.backlinks')")
        let struck = await stage.js("getComputedStyle(document.querySelector('a[href=\"never-written.md\"]')).textDecorationLine") as? String
        XCTAssertEqual(struck, "line-through", "a link to a missing document is struck through")
        let gone = await stage.js("getComputedStyle(document.querySelector('a[href=\"../features/gone/feature.md\"]')).textDecorationLine") as? String
        XCTAssertEqual(gone, "line-through", "a link to a missing file is struck through")
        let live = await stage.js("(function(){var a=Array.from(document.querySelectorAll('.md a[href$=\".md\"]')).filter(function(a){return !a.closest('.backlinks') && a.getAttribute('href').indexOf('never')<0 && a.getAttribute('href').indexOf('gone')<0;})[0]; return a ? getComputedStyle(a).textDecorationLine : 'none';})()") as? String
        XCTAssertEqual(live, "none", "a link that leads somewhere is left alone")
        let titleShown = await stage.js("getComputedStyle(document.querySelector('.md > h1')).display") as? String
        XCTAssertEqual(titleShown, "none", "the title is in the header, not twice")
        let backlinks = await stage.js("document.querySelectorAll('.backlinks li a').length") as? Int
        XCTAssertEqual(backlinks, document.linkedFrom.count, "Linked from lists every document that links here")
        stage.note("knowledge/\(document.slug).md (area \(area)): \(backlinks ?? -1) linked from, dead links struck through")
        for look in Self.looks { await stage.shot("k1-knowledge-document-\(look.suffix)", appearance: look.appearance) }
        _ = await stage.js("document.querySelector('.backlinks').scrollIntoView({block: 'end'})")
        for look in Self.looks { await stage.shot("k2-knowledge-linked-from-\(look.suffix)", appearance: look.appearance) }

        // Linked from follows a link to the document that links here.
        let first = try XCTUnwrap(document.linkedFrom.first)
        _ = await stage.js("document.querySelector('.backlinks li a').click()")
        await stage.wait("a Linked from entry opens its document") { navigation.knowledgeSlug == first }
        navigation.knowledgeSlug = document.slug
        await stage.settle()

        navigation.knowledgeQuery = "deploy worker"
        await stage.pause(0.8)
        await stage.settle()
        let hits = snapshot.hits("deploy worker")
        XCTAssertFalse(hits.isEmpty, "the search has results")
        stage.note("search \"deploy worker\": \(hits.count) results")
        for look in Self.looks { await stage.shot("k3-knowledge-search-\(look.suffix)", appearance: look.appearance) }

        navigation.knowledgeQuery = ""
        navigation.showsKnowledgeProblems = true
        await stage.settle()
        XCTAssertTrue(snapshot.problems.contains { $0.file == document.slug + ".md" && $0.kind == .brokenLink })
        stage.note("problems: \(snapshot.problems.count) to fix, \(snapshot.warnings.count) warnings")
        for look in Self.looks { await stage.shot("k4-knowledge-problems-\(look.suffix)", appearance: look.appearance) }
        navigation.showsKnowledgeProblems = false

        // MARK: Issues

        let issues = IssuesSnapshot.load(docs: docs)
        let filter = ["severity:major", "severity:minor", "system:cms"]
        let filtered = IssueTracker.filter(issues.open, tags: filter)
        let picked = try XCTUnwrap(filtered.first { row in issues.thread(row.id).map { $0.markdown.contains("![") || $0.markdown.contains("<svg") } ?? false }
            ?? filtered.first { issues.thread($0.id) != nil }, "a filtered row with a thread")
        model.page = .issues
        navigation.issueTags = filter
        navigation.issueID = picked.id
        await stage.settle()
        await stage.waitJS("the thread is rendered", "!!document.querySelector('.md h2')")
        stage.note("issues New: \(filtered.count) of \(issues.open.count) rows for \(filter); thread \(picked.id)")
        for look in Self.looks { await stage.shot("i1-issues-new-filtered-thread-\(look.suffix)", appearance: look.appearance) }

        navigation.issueSort = .idAscending
        await stage.settle()
        await stage.shot("i2-issues-new-sorted-by-id-light", appearance: .aqua)
        navigation.issueSort = .table

        navigation.showsIssueArchive = true
        navigation.issueQuery = "csrf"
        let found = IssueTracker.filter(issues.archive, query: "csrf")
        navigation.issueID = found.first { issues.thread($0.id) != nil }?.id
        await stage.settle()
        stage.note("issues Archive: \(found.count) of \(issues.archive.count) rows for \"csrf\"")
        for look in Self.looks { await stage.shot("i3-issues-archive-search-\(look.suffix)", appearance: look.appearance) }

        // MARK: A 900pt window, and the pane such a window leaves beside the sidebar

        for (name, width) in [("900", CGFloat(900)), ("640-pane", CGFloat(640))] {
            stage.show(root, size: NSSize(width: width, height: 700))
            model.page = .issues
            navigation.showsIssueArchive = false
            navigation.issueQuery = ""
            navigation.issueID = picked.id
            await stage.settle()
            for look in Self.looks { await stage.shot("w\(name)-issues-\(look.suffix)", appearance: look.appearance) }
            navigation.issueID = nil
            await stage.settle()
            await stage.shot("w\(name)-issues-no-thread-light", appearance: .aqua)
            model.page = .knowledge
            await stage.settle()
            for look in Self.looks { await stage.shot("w\(name)-knowledge-\(look.suffix)", appearance: look.appearance) }
            navigation.showsKnowledgeProblems = true
            await stage.settle()
            await stage.shot("w\(name)-knowledge-problems-light", appearance: .aqua)
            navigation.showsKnowledgeProblems = false
        }
        try? files.removeItem(at: scratch)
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
