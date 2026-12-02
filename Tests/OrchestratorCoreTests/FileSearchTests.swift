import Foundation
import XCTest
@testable import OrchestratorCore

final class FileSearchTests: XCTestCase {
    // MARK: Names

    func testNameTiersRankExactPrefixSubstringHump() throws {
        let exact = try XCTUnwrap(NameMatcher.match("gitchanges", in: "GitChanges.swift"))
        let prefix = try XCTUnwrap(NameMatcher.match("gitch", in: "GitChanges.swift"))
        let substring = try XCTUnwrap(NameMatcher.match("changes", in: "GitChanges.swift"))
        let hump = try XCTUnwrap(NameMatcher.match("gcm", in: "GitChangesModel.swift"))
        XCTAssertGreaterThan(exact.score, prefix.score)
        XCTAssertGreaterThan(prefix.score, substring.score)
        XCTAssertGreaterThan(substring.score, hump.score)
        XCTAssertEqual(hump.ranges, [0..<1, 3..<4, 10..<11])
        XCTAssertEqual(substring.ranges, [3..<10])
    }

    func testCamelHumpsTakeWordStartsAndContinuations() {
        XCTAssertNotNil(NameMatcher.match("GitChMod", in: "GitChangesModel.swift"))
        XCTAssertNotNil(NameMatcher.match("urlse", in: "URLSessionTask.swift"))
        XCTAssertNotNil(NameMatcher.match("pws", in: "ProjectWorkspaceSidebar.swift"))
        // `h` isn't a word start, and nothing continues into it.
        XCTAssertNil(NameMatcher.match("gh", in: "GitChanges.swift"))
    }

    func testWildcards() throws {
        let star = try XCTUnwrap(NameMatcher.match("git*chang", in: "GitChangesView.swift"))
        XCTAssertEqual(star.ranges, [0..<8])
        XCTAssertNotNil(NameMatcher.match("*.scm", in: "highlights.scm"))
        XCTAssertNotNil(NameMatcher.match("file?iew", in: "FileViewer.swift"))
        XCTAssertNil(NameMatcher.match("file?view", in: "FileViewer.swift"))
        // A space is a `*`.
        XCTAssertNotNil(NameMatcher.match("git view", in: "GitChangesView.swift"))
        XCTAssertNil(NameMatcher.match("***", in: "anything"))
    }

    func testRankingAndPathQueries() {
        let index = FileIndex(root: "/r", paths: [
            "Tests/GitChangesTests.swift",
            "Sources/Core/GitChanges.swift",
            "Sources/UI/GitChangesView.swift",
            "README.md",
        ])
        let names = FileSearch.names("gitchanges", in: index).results.map(\.path)
        XCTAssertEqual(names.first, "Sources/Core/GitChanges.swift")
        XCTAssertEqual(names.count, 3)

        // A recently opened file wins inside its tier.
        let recent = FileSearch.names("gitchangesv", in: index, recent: ["Sources/UI/GitChangesView.swift"]).results
        XCTAssertEqual(recent.first?.path, "Sources/UI/GitChangesView.swift")

        // A hump can't reach into the extension.
        let humps = FileSearch.names("gcm", in: FileIndex(root: "/r", paths: [
            "docs/giving-claude-a-voice.md", "Sources/Orchestrator/Views/Projects/FileTree/GitChangesModel.swift",
        ])).results.map(\.path)
        XCTAssertEqual(humps.first, "Sources/Orchestrator/Views/Projects/FileTree/GitChangesModel.swift")

        let byPath = FileSearch.names("ui/git", in: index).results
        XCTAssertEqual(byPath.map(\.path), ["Sources/UI/GitChangesView.swift"])
        XCTAssertEqual(byPath.first?.nameRanges, [0..<3])
        XCTAssertEqual(byPath.first?.folderRanges, [8..<10])
    }

    func testExtensionsAreOnlySearchedWhenTheQueryHasADot() {
        let index = FileIndex(root: "/r", paths: ["README.md", "docs/notes.md", "Package.swift", ".gitignore", "md/tool.swift"])
        XCTAssertEqual(FileSearch.names("md", in: index).results.map(\.path), [])
        XCTAssertEqual(FileSearch.names("swift", in: index).results.map(\.path), [])
        XCTAssertEqual(FileSearch.names("Package.swift", in: index).results.first?.path, "Package.swift")
        XCTAssertEqual(Set(FileSearch.names("*.md", in: index).results.map(\.path)), ["README.md", "docs/notes.md"])
        XCTAssertEqual(FileSearch.names("gitignore", in: index).results.map(\.path), [".gitignore"])
        XCTAssertEqual(NameMatcher.searchable("docs/notes.md", for: "notes"), "docs/notes")
        XCTAssertEqual(NameMatcher.searchable("archive.tar.gz", for: "tar"), "archive.tar")
    }

    func testTypeFilter() {
        let index = FileIndex(root: "/r", paths: ["a.swift", "b.swift", "c.md", "Makefile"])
        XCTAssertEqual(index.typeCounts.map(\.type), ["swift", "", "md"])
        XCTAssertEqual(index.filtered(types: ["md", ""]).paths, ["c.md", "Makefile"])
        XCTAssertEqual(index.filtered(types: []).paths.count, 4)
    }

    // MARK: Content

    private func hits(_ text: String, _ query: String) -> [ContentHit] {
        guard let pattern = ContentPattern(query) else { return [] }
        return ContentSearch.search(data: Data(text.utf8), relativePath: "f", pattern: pattern)?.hits ?? []
    }

    func testLiteralSmartCaseAndOneHitPerLine() {
        let text = "let a = gitChanges\nnothing here\n  GitChanges and gitchanges\n"
        XCTAssertEqual(hits(text, "gitchanges").map(\.line), [1, 3])
        XCTAssertEqual(hits(text, "GitChanges").map(\.line), [3])
        let first = hits(text, "gitchanges")[0]
        XCTAssertEqual(first.before, "let a = ")
        XCTAssertEqual(first.match, "gitChanges")
        XCTAssertEqual(first.utf16Column, 8)
        XCTAssertEqual(first.utf16Length, 10)
        // Leading whitespace is dropped from the snippet, not the column.
        XCTAssertEqual(hits(text, "GitChanges")[0].utf16Column, 2)
    }

    func testWildcardsStayInsideOneLine() {
        let text = "commit with git after meaningful changes so\ngit\nchanges\n"
        let found = hits(text, "git*chang")
        XCTAssertEqual(found.map(\.line), [1])
        XCTAssertEqual(found[0].match, "git after meaningful chang")
        XCTAssertEqual(hits("color: red\ncolour: red\n", "colo?r").map(\.line), [2])
    }

    func testColumnsCountUTF16AndBinaryIsSkipped() {
        let found = hits("“quoted” 🙂 needle\n", "needle")
        XCTAssertEqual(found.first?.utf16Column, 12)
        var binary = Data("needle".utf8)
        binary.append(0)
        XCTAssertNil(ContentSearch.search(data: binary, relativePath: "b", pattern: ContentPattern("needle")!))
        XCTAssertNil(ContentPattern("a"))
        XCTAssertNil(ContentPattern("*?*"))
    }

    // MARK: Index + streaming

    func testIndexRespectsGitignoreAndStreamsContent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filesearch-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir + "/src", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/build", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func git(_ args: String...) { _ = Worktrees.runGit(args: ["-c", "user.email=t@t", "-c", "user.name=t"] + args, cwd: dir) }
        git("init", "-q")
        try "build/\n".write(toFile: dir + "/.gitignore", atomically: true, encoding: .utf8)
        try "let needle = 1\n".write(toFile: dir + "/src/a.swift", atomically: true, encoding: .utf8)
        try "needle in an ignored file\n".write(toFile: dir + "/build/out.txt", atomically: true, encoding: .utf8)
        git("add", ".gitignore", "src/a.swift")
        git("commit", "-q", "-m", "init")
        try "untracked needle\n".write(toFile: dir + "/src/new.swift", atomically: true, encoding: .utf8)

        let index = FileIndex.load(root: dir, includeIgnored: false)
        XCTAssertEqual(Set(index.paths), [".gitignore", "src/a.swift", "src/new.swift"])
        let withIgnored = FileIndex.load(root: dir, includeIgnored: true)
        XCTAssertTrue(withIgnored.paths.contains("build/out.txt"))

        var files: [ContentFileHits] = []
        let searched = FileSearch.content(ContentPattern("needle")!, in: index, chunkSize: 2, isCancelled: { false }) { files += $0 }
        XCTAssertEqual(searched, 3)
        XCTAssertEqual(files.map(\.path).sorted(), ["src/a.swift", "src/new.swift"])
        XCTAssertEqual(FileSearch.content(ContentPattern("needle")!, in: index, isCancelled: { true }) { _ in XCTFail() }, 0)
    }
}
