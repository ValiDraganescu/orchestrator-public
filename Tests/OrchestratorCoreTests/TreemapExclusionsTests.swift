import XCTest
@testable import OrchestratorCore

final class TreemapExclusionsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        TestNamespaceIsolation.activate()
    }

    // MARK: - Probe table (the standard exclusion set)

    private let standard = ["node_modules", ".*", "dist", "build", ".build",
                            "coverage", "*.log", "**/*.min.js", "vendor/**"]

    func testProbeTableBareNamesMatchAnyComponentAndNothingElse() {
        let compiled = TreemapExclusions.compile(standard)
        func excluded(_ path: String) -> Bool { TreemapExclusions.isExcluded(path, compiled) }

        // Bare name at any depth.
        XCTAssertTrue(excluded("node_modules/react/index.js"))
        XCTAssertTrue(excluded("packages/a/node_modules/b/x.js"))
        // ...but only a whole component, never a substring of one.
        XCTAssertFalse(excluded("src/node_modules_shim.ts"))

        XCTAssertTrue(excluded("dist/app.js"))
        XCTAssertFalse(excluded("src/redistribute.ts"))

        // `build` matches the component wherever it sits — but not a file
        // that merely contains the word, and not a longer component.
        XCTAssertTrue(excluded("docs/build/index.html"))
        XCTAssertFalse(excluded("buildkit/x.go"))
        XCTAssertFalse(excluded("foo.build.js"))

        // `.*` matches any dot component at any depth.
        XCTAssertTrue(excluded(".build/debug/x"))
        XCTAssertTrue(excluded(".github/workflows/ci.yml"))
        XCTAssertTrue(excluded("src/.hidden/x.ts"))

        XCTAssertTrue(excluded("src/a.min.js"))     // **/*.min.js
        XCTAssertTrue(excluded("vendor/lib/x.c"))   // vendor/**
        XCTAssertTrue(excluded("server.log"))       // *.log
    }

    // MARK: - Wildcards, anchoring, directory-only, case

    func testWildcardsNeverCrossASlashAndSlashedPatternsAreAnchored() {
        let compiled = TreemapExclusions.compile(["*.js", "docs/build", "a/**/b", "logs/"])
        func excluded(_ path: String) -> Bool { TreemapExclusions.isExcluded(path, compiled) }

        // A bare glob matches the component at any depth.
        XCTAssertTrue(excluded("x.js"))
        XCTAssertTrue(excluded("src/x.js"))
        XCTAssertFalse(excluded("src/x.jsx"))

        // Slashed patterns are anchored at the project root.
        XCTAssertTrue(excluded("docs/build/index.html"))
        XCTAssertFalse(excluded("src/docs/build/x"))

        // `**` spans zero or more directories.
        XCTAssertTrue(excluded("a/b/f.txt"))
        XCTAssertTrue(excluded("a/x/b/f.txt"))
        XCTAssertTrue(excluded("a/x/y/b/f.txt"))
        XCTAssertFalse(excluded("a/bc/f.txt"))

        // Trailing `/` is directory-only: a *file* named `logs` stays.
        XCTAssertTrue(excluded("logs/today.txt"))
        XCTAssertFalse(excluded("logs"))

        // Case-sensitive. (Checked against `dist` alone — in the set above
        // `app.js` would match the bare `*.js` pattern regardless of case.)
        XCTAssertFalse(TreemapExclusions.isExcluded("Dist/app.js", TreemapExclusions.compile(["dist"])))
        XCTAssertTrue(TreemapExclusions.isExcluded("dist/app.js", TreemapExclusions.compile(["dist"])))
    }

    func testAnchoredDirectoryOnlyAndTrailingSubtreePatterns() {
        // `vendor/**` needs something *under* vendor; the folder row itself
        // is the thing being excluded, not a match target on its own.
        let subtree = TreemapExclusions.compile(["vendor/**"])
        XCTAssertTrue(TreemapExclusions.isExcluded("vendor/a/b.c", subtree))
        XCTAssertFalse(TreemapExclusions.isExcluded("vendorish/a.c", subtree))

        // A leading `/` is accepted and means the same as no leading slash.
        let rooted = TreemapExclusions.compile(["/dist"])
        XCTAssertTrue(TreemapExclusions.isExcluded("dist/app.js", rooted))
        XCTAssertFalse(TreemapExclusions.isExcluded("src/dist/app.js", rooted))

        // `?` matches exactly one character and does not cross `/`.
        let single = TreemapExclusions.compile(["a?.txt"])
        XCTAssertTrue(TreemapExclusions.isExcluded("ab.txt", single))
        XCTAssertFalse(TreemapExclusions.isExcluded("abc.txt", single))

        // An empty pattern list excludes nothing.
        XCTAssertFalse(TreemapExclusions.isExcluded("anything/at/all.txt", TreemapExclusions.compile([])))
        XCTAssertTrue(TreemapExclusions.compile([]).isEmpty)
    }

    // MARK: - Parsing

    func testParseSkipsCommentsHeadingsBlanksAndFencedBlocks() {
        let text = "# Treemap exclusions\n\n```\nexample_in_fence\n```\nnode_modules\n  dist  \n# trailing comment\n"
        XCTAssertEqual(TreemapExclusions.parse(text), ["node_modules", "dist"])
    }

    // MARK: - Files: union, mtime invalidation, seed-once

    /// Point `globalPath` at a scratch directory by moving any existing file
    /// aside, so the test never depends on (or clobbers) a real list.
    private func withScratchGlobal(_ body: (String) throws -> Void) rethrows {
        let path = TreemapExclusions.globalPath
        let fm = FileManager.default
        let saved = fm.contents(atPath: path)
        try? fm.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? fm.removeItem(atPath: path)
        defer {
            try? fm.removeItem(atPath: path)
            if let saved { fm.createFile(atPath: path, contents: saved) }
        }
        try body(path)
    }

    private func makeTempProject() -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemap-exclusions-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    func testGlobalAndProjectFilesAreUnionedAndRereadOnMtimeChange() throws {
        try withScratchGlobal { globalPath in
            let project = makeTempProject()
            defer { try? FileManager.default.removeItem(atPath: project) }

            try "dist\n".write(toFile: globalPath, atomically: true, encoding: .utf8)
            let projectFile = TreemapExclusions.projectPath(projectRoot: project)
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: projectFile).deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try "generated\n".write(toFile: projectFile, atomically: true, encoding: .utf8)

            var compiled = TreemapExclusions.load(projectRoot: project)
            XCTAssertTrue(TreemapExclusions.isExcluded("dist/a.js", compiled))
            XCTAssertTrue(TreemapExclusions.isExcluded("generated/b.js", compiled))
            XCTAssertFalse(TreemapExclusions.isExcluded("src/c.js", compiled))

            // Rewrite the project file with a strictly later mtime: the
            // cached parse must be invalidated.
            try "src\n".write(toFile: projectFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: projectFile)

            compiled = TreemapExclusions.load(projectRoot: project)
            XCTAssertTrue(TreemapExclusions.isExcluded("src/c.js", compiled))
            XCTAssertTrue(TreemapExclusions.isExcluded("dist/a.js", compiled))
            XCTAssertFalse(TreemapExclusions.isExcluded("generated/b.js", compiled))

            // A missing project file yields the global patterns only.
            try FileManager.default.removeItem(atPath: projectFile)
            compiled = TreemapExclusions.load(projectRoot: project)
            XCTAssertTrue(TreemapExclusions.isExcluded("dist/a.js", compiled))
            XCTAssertFalse(TreemapExclusions.isExcluded("generated/b.js", compiled))

            // No project at all is fine too.
            XCTAssertTrue(TreemapExclusions.isExcluded("dist/a.js", TreemapExclusions.load(projectRoot: nil)))
        }
    }

    func testLoadDoesNotSeedTheGlobalFile() {
        withScratchGlobal { globalPath in
            _ = TreemapExclusions.load(projectRoot: nil)
            XCTAssertFalse(FileManager.default.fileExists(atPath: globalPath),
                           "load() must not create the global file — ensureGlobalFile() does that")
        }
    }

    func testEnsureGlobalFileSeedsOnceAndNeverOverwrites() throws {
        try withScratchGlobal { globalPath in
            let returned = TreemapExclusions.ensureGlobalFile()
            XCTAssertEqual(returned, globalPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: globalPath))
            let seeded = try String(contentsOfFile: globalPath, encoding: .utf8)
            XCTAssertEqual(TreemapExclusions.parse(seeded),
                           ["node_modules", ".*", "dist", "build", ".build"])

            try "custom\n".write(toFile: globalPath, atomically: true, encoding: .utf8)
            TreemapExclusions.ensureGlobalFile()
            XCTAssertEqual(try String(contentsOfFile: globalPath, encoding: .utf8), "custom\n")
        }
    }

    func testEnsureProjectFileCreatesOrchestratorDirAndPreservesEdits() throws {
        let project = makeTempProject()
        defer { try? FileManager.default.removeItem(atPath: project) }

        let path = TreemapExclusions.ensureProjectFile(projectRoot: project)
        XCTAssertEqual(path, project + "/" + TreemapExclusions.projectRelativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(TreemapExclusions.parse(try String(contentsOfFile: path, encoding: .utf8)).isEmpty)

        try "generated\n".write(toFile: path, atomically: true, encoding: .utf8)
        TreemapExclusions.ensureProjectFile(projectRoot: project)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "generated\n")
    }

    /// What the pane's Refresh button picks up after the user edits the file
    /// the "Edit Project Exclusions…" menu item opened: `refresh()` calls
    /// `load(projectRoot:)` on every run, so a pattern written into a
    /// freshly-seeded project file takes effect on the next scan with no
    /// restart and no watcher.
    func testProjectPatternsTakeEffectOnTheNextLoad() throws {
        try withScratchGlobal { _ in
            let project = makeTempProject()
            defer { try? FileManager.default.removeItem(atPath: project) }

            // Seeded from the template: no active patterns, so nothing that
            // the project file could be credited with excluding yet.
            let path = TreemapExclusions.ensureProjectFile(projectRoot: project)
            XCTAssertFalse(TreemapExclusions.isExcluded(
                "src/a.swift", TreemapExclusions.load(projectRoot: project)))

            try "src\n".write(toFile: path, atomically: true, encoding: .utf8)

            XCTAssertTrue(TreemapExclusions.isExcluded(
                "src/a.swift", TreemapExclusions.load(projectRoot: project)),
                "a pattern added to the project file must apply on the next refresh")
        }
    }
}
