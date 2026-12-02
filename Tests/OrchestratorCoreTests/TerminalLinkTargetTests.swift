import XCTest
@testable import OrchestratorCore

/// `TerminalLinkTarget.resolve` — the sorter between URLs, files with a
/// line suffix, and directories, with a fake filesystem so the relative-path
/// lookup order (cwd, then project root) is pinned without touching disk.
final class TerminalLinkTargetTests: XCTestCase {

    private let cwd = "/repo/packages/api"
    private let root = "/repo"

    /// `files` are regular files, `dirs` are directories; everything else is
    /// absent.
    private func fs(files: Set<String> = [], dirs: Set<String> = []) -> (String) -> (Bool, Bool) {
        { path in
            if files.contains(path) { return (true, false) }
            if dirs.contains(path) { return (true, true) }
            return (false, false)
        }
    }

    private func resolve(_ link: String, files: Set<String> = [], dirs: Set<String> = []) -> TerminalLinkTarget? {
        TerminalLinkTarget.resolve(link: link, cwd: cwd, projectRoot: root, exists: fs(files: files, dirs: dirs))
    }

    // MARK: URLs

    func testHTTPURLStaysAURL() {
        XCTAssertEqual(resolve("https://example.com/a?b=1"), .url(URL(string: "https://example.com/a?b=1")!))
        XCTAssertEqual(resolve("mailto:me@example.com"), .url(URL(string: "mailto:me@example.com")!))
    }

    func testFileURLBecomesAPath() {
        XCTAssertEqual(
            resolve("file:///repo/README.md", files: ["/repo/README.md"]),
            .file(path: "/repo/README.md", line: 1))
    }

    func testUnknownSchemeLookingPathIsNotAURL() {
        // `foo.ts:19` has the shape `scheme:rest`; it must be read as a path.
        XCTAssertNil(TerminalLinkTarget.scheme(of: "src/foo.ts:19"))
        XCTAssertEqual(
            resolve("foo.ts:19", files: ["/repo/packages/api/foo.ts"]),
            .file(path: "/repo/packages/api/foo.ts", line: 19))
    }

    // MARK: Line suffix

    func testLineSuffixIsPeeled() {
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b.ts:19").1, 19)
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b.ts:19").0, "a/b.ts")
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b.ts:19:4").0, "a/b.ts")
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b.ts:19:4").1, 19)
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b.ts").1, 1)
        // Not a line: the colon is part of the name.
        XCTAssertEqual(TerminalLinkTarget.splitLineSuffix("a/b:c").0, "a/b:c")
    }

    // MARK: Lookup order

    func testRelativePathPrefersCwdOverProjectRoot() {
        let target = resolve(
            "src/x.ts:7",
            files: ["/repo/packages/api/src/x.ts", "/repo/src/x.ts"])
        XCTAssertEqual(target, .file(path: "/repo/packages/api/src/x.ts", line: 7))
    }

    func testRelativePathFallsBackToProjectRoot() {
        // Claude cites paths from the repo root even when the shell sits in
        // a package directory.
        let target = resolve("src/server/openapi/routes/bookings.ts", files: ["/repo/src/server/openapi/routes/bookings.ts"])
        XCTAssertEqual(target, .file(path: "/repo/src/server/openapi/routes/bookings.ts", line: 1))
    }

    func testDotSlashAndParentSegmentsAreStandardized() {
        XCTAssertEqual(
            TerminalLinkTarget.candidates(for: "./a/../b.txt", cwd: "/x/y", projectRoot: "/x"),
            ["/x/y/b.txt", "/x/b.txt"])
    }

    func testAbsoluteAndTildePathsAreTheirOnlyCandidate() {
        XCTAssertEqual(TerminalLinkTarget.candidates(for: "/etc/hosts", cwd: cwd, projectRoot: root), ["/etc/hosts"])
        let home = NSHomeDirectory()
        XCTAssertEqual(TerminalLinkTarget.candidates(for: "~/notes.md", cwd: cwd, projectRoot: root), ["\(home)/notes.md"])
    }

    func testDirectoryIsReportedAsDirectory() {
        XCTAssertEqual(resolve("src/", dirs: ["/repo/packages/api/src"]), .directory("/repo/packages/api/src"))
    }

    func testMissingPathResolvesToNil() {
        XCTAssertNil(resolve("src/nope.ts:3"))
        XCTAssertNil(resolve("   "))
    }

    func testNoCwdAndNoRootStillHandlesAbsolutePaths() {
        let target = TerminalLinkTarget.resolve(
            link: "/repo/a.swift:12", cwd: nil, projectRoot: nil, exists: fs(files: ["/repo/a.swift"]))
        XCTAssertEqual(target, .file(path: "/repo/a.swift", line: 12))
        XCTAssertNil(TerminalLinkTarget.resolve(link: "a.swift", cwd: nil, projectRoot: nil, exists: fs()))
    }
}
