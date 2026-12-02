import XCTest
@testable import OrchestratorCore

/// Scanner tests run against real temp directories — the whole point of the
/// engine is what `read(2)`, `stat(2)` and `git ls-files` actually report, so
/// there is nothing worth faking here.
final class TreemapScannerTests: XCTestCase {

    private var root: String = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "treemap-scan-" + UUID().uuidString
        try FileManager.default.createDirectory(
            atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    // MARK: - Helpers

    private func write(_ relative: String, _ contents: String) {
        let full = root + "/" + relative
        try? FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try? contents.write(toFile: full, atomically: true, encoding: .utf8)
    }

    private func writeBytes(_ relative: String, _ bytes: [UInt8]) {
        let full = root + "/" + relative
        try? FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full, contents: Data(bytes))
    }

    /// a.txt 3 lines, src/b.swift 5 lines, src/deep/c.swift 1 newline,
    /// img.bin binary.
    private func seedStandardTree() {
        write("a.txt", "one\ntwo\nthree\n")
        write("src/b.swift", "1\n2\n3\n4\n5\n")
        write("src/deep/c.swift", "first\nsecond")            // no trailing \n → 1
        var binary = [UInt8](repeating: 0x41, count: 100)
        binary[10] = 0                                         // NUL inside first 8 KB
        writeBytes("img.bin", binary)
    }

    private func noExclusions() -> TreemapExclusions.Compiled {
        TreemapExclusions.compile([])
    }

    // MARK: - Line counts, binaries, aggregation

    func testCountsLinesAggregatesAndKeepsBinariesAtZero() async throws {
        seedStandardTree()
        let scanner = TreemapScanner(rootPath: root)
        let result = await scanner.scan(exclusions: noExclusions())

        XCTAssertEqual(result.root.lines, 3 + 5 + 1)
        XCTAssertEqual(result.root.fileCount, 4, "the binary is in the tree, with zero lines")
        XCTAssertEqual(result.binaryCount, 1)
        XCTAssertEqual(result.fileCount, 4)
        XCTAssertEqual(result.totalLines, 9)

        let src = try XCTUnwrap(result.root.node(atPath: "src"))
        XCTAssertEqual(src.lines, 6)
        XCTAssertEqual(src.fileCount, 2)
        XCTAssertEqual(src.children.map(\.name), ["b.swift", "deep"], "lines descending")

        XCTAssertEqual(result.root.node(atPath: "img.bin")?.lines, 0)
        XCTAssertEqual(result.root.node(atPath: "src/deep/c.swift")?.lines, 1)

        // Root children sorted by lines descending.
        let rootLines = result.root.children.map(\.lines)
        XCTAssertEqual(rootLines, rootLines.sorted(by: >))
    }

    func testNodeAtPathAndAncestryLinks() async throws {
        seedStandardTree()
        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions())

        XCTAssertTrue(result.root.node(atPath: "") === result.root)
        XCTAssertNil(result.root.node(atPath: "nope/missing.swift"))

        let deep = try XCTUnwrap(result.root.node(atPath: "src/deep/c.swift"))
        XCTAssertEqual(deep.depth, 3)
        XCTAssertEqual(deep.ancestors.map(\.path), ["", "src", "src/deep"], "root first")
        XCTAssertEqual(deep.parent?.name, "deep")
    }

    func testTopIndexIsTheTopLevelFolderAncestor() async throws {
        seedStandardTree()
        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions())

        XCTAssertEqual(result.root.topIndex, -1)
        XCTAssertEqual(result.root.node(atPath: "a.txt")?.topIndex, -1, "root-level file")

        let src = try XCTUnwrap(result.root.node(atPath: "src"))
        let srcIndex = try XCTUnwrap(result.root.children.firstIndex(where: { $0 === src }))
        XCTAssertEqual(src.topIndex, srcIndex)
        XCTAssertEqual(result.root.node(atPath: "src/deep/c.swift")?.topIndex, srcIndex,
                       "the whole subtree shares the top folder's hue key")
    }

    // MARK: - Exclusions

    func testExclusionsRemoveSubtreesBeforeReading() async throws {
        seedStandardTree()
        let scanner = TreemapScanner(rootPath: root)
        let result = await scanner.scan(exclusions: TreemapExclusions.compile(["src"]))

        XCTAssertNil(result.root.node(atPath: "src"))
        XCTAssertEqual(result.excludedCount, 2)
        XCTAssertEqual(result.fileCount, 2)
        XCTAssertEqual(result.root.lines, 3, "only a.txt is left with lines")
    }

    // MARK: - Universe listing

    func testNonGitRootWalksDiskAndDoesNotFollowSymlinks() throws {
        write("x.md", "x\n")
        write("sub/y.md", "y\n")
        try FileManager.default.createSymbolicLink(
            atPath: root + "/link", withDestinationPath: root + "/sub")

        let listed = try XCTUnwrap(TreemapScanner.listUniverse(rootPath: root))
        XCTAssertEqual(Set(listed), ["x.md", "sub/y.md"],
                       "the symlink is neither listed nor traversed")
    }

    func testGitRootUsesLsFilesAndHonoursGitignore() throws {
        write("tracked.txt", "t\n")
        write("untracked.txt", "u\n")
        write("ignored.txt", "i\n")
        write(".gitignore", "ignored.txt\n")

        XCTAssertEqual(Worktrees.runGit(args: ["init"], cwd: root).exit, 0)
        XCTAssertEqual(Worktrees.runGit(args: ["add", "tracked.txt"], cwd: root).exit, 0)

        let listed = try XCTUnwrap(TreemapScanner.listUniverse(rootPath: root))
        XCTAssertTrue(listed.contains("tracked.txt"))
        XCTAssertTrue(listed.contains("untracked.txt"))
        XCTAssertTrue(listed.contains(".gitignore"))
        XCTAssertFalse(listed.contains("ignored.txt"), "gitignored files are not in the universe")
    }

    /// The bug of 2026-09-15: `runGit` waited for exit before reading the
    /// pipe, so a listing over the 64 KB pipe buffer blocked git on write and
    /// the app on git — the treemap sat on "Scanning…" forever. 3000 paths of
    /// ~40 bytes is ~120 KB, the shape of the project that hung.
    func testGitListingLargerThanThePipeBufferDoesNotHang() throws {
        XCTAssertEqual(Worktrees.runGit(args: ["init"], cwd: root).exit, 0)
        for i in 0..<3000 {
            write("directory-\(i % 30)/some-longer-file-name-\(i).txt", "x\n")
        }
        let done = expectation(description: "listing returns")
        var count = 0
        DispatchQueue.global().async {
            count = TreemapScanner.listUniverse(rootPath: self.root)?.count ?? -1
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(count, 3000)
    }

    func testListUniverseReturnsNilForAnUnreadableRoot() {
        XCTAssertNil(TreemapScanner.listUniverse(rootPath: root + "/does-not-exist"))
    }

    // MARK: - Cache

    func testCacheReusesUnchangedAndRereadsOnChange() async throws {
        write("a.txt", "1\n2\n")
        let scanner = TreemapScanner(rootPath: root)

        let first = await scanner.scan(exclusions: noExclusions())
        XCTAssertEqual(first.root.node(atPath: "a.txt")?.lines, 2)
        let cacheAfterFirst = scanner.cacheCount
        XCTAssertEqual(cacheAfterFirst, 1)

        // A second scan with nothing changed: same totals, same cache.
        let second = await scanner.scan(exclusions: noExclusions())
        XCTAssertEqual(second.root.lines, first.root.lines)
        XCTAssertEqual(scanner.cacheCount, cacheAfterFirst)

        // Rewrite with a different size → the (mtime, size) key moves.
        write("a.txt", "1\n2\n3\n4\n5\n6\n7\n")
        let third = await scanner.scan(exclusions: noExclusions())
        XCTAssertEqual(third.root.node(atPath: "a.txt")?.lines, 7)

        // Delete → the record is evicted and the node is gone.
        write("b.txt", "b\n")
        _ = await scanner.scan(exclusions: noExclusions())
        let beforeDelete = scanner.cacheCount
        try FileManager.default.removeItem(atPath: root + "/b.txt")
        let fourth = await scanner.scan(exclusions: noExclusions())
        XCTAssertEqual(scanner.cacheCount, beforeDelete - 1)
        XCTAssertNil(fourth.root.node(atPath: "b.txt"))
    }

    // MARK: - count() seam

    func testCountSeamCountsNewlinesAndSniffsNul() throws {
        write("plain.txt", "a\nb\nc\n")
        var buffer = [UInt8](repeating: 0, count: TreemapScanner.bufferSize)

        let fd = (root + "/plain.txt").withCString { open($0, O_RDONLY) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        let plain = TreemapScanner.count(fd: fd, buffer: &buffer)
        close(fd)
        XCTAssertEqual(plain.lines, 3)
        XCTAssertEqual(plain.bytes, 6)
        XCTAssertFalse(plain.isBinary)

        // A NUL past the 8 KB sniff window must NOT mark the file binary.
        var late = [UInt8](repeating: 0x0A, count: TreemapScanner.sniffLimit + 100)
        late[TreemapScanner.sniffLimit + 50] = 0
        writeBytes("late.bin", late)
        let fd2 = (root + "/late.bin").withCString { open($0, O_RDONLY) }
        XCTAssertGreaterThanOrEqual(fd2, 0)
        let lateResult = TreemapScanner.count(fd: fd2, buffer: &buffer)
        close(fd2)
        XCTAssertFalse(lateResult.isBinary, "only the first 8 KB are sniffed")
        XCTAssertEqual(lateResult.bytes, TreemapScanner.sniffLimit + 100)
    }

    func testFileLargerThanTheBufferCountsEveryLine() throws {
        // A buffer deliberately smaller than the file, so count() must loop.
        write("big.txt", String(repeating: "x\n", count: 3000))
        var small = [UInt8](repeating: 0, count: 512)

        let fd = (root + "/big.txt").withCString { open($0, O_RDONLY) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        let result = TreemapScanner.count(fd: fd, buffer: &small)
        close(fd)

        XCTAssertEqual(result.lines, 3000, "line counting spans read boundaries")
        XCTAssertEqual(result.bytes, 6000)
        XCTAssertFalse(result.isBinary)
    }

    func testNulAfterTheFirstReadCannotFlipAFileToBinary() throws {
        // NUL in a *later* read, past the sniff window: still text.
        var bytes = [UInt8](repeating: 0x0A, count: 4096)
        bytes.append(contentsOf: [UInt8](repeating: 0x41, count: 4096))
        bytes.append(0)
        writeBytes("tail-nul.txt", bytes)
        var small = [UInt8](repeating: 0, count: 512)

        let fd = (root + "/tail-nul.txt").withCString { open($0, O_RDONLY) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        let result = TreemapScanner.count(fd: fd, buffer: &small)
        close(fd)

        XCTAssertFalse(result.isBinary, "only the first read is sniffed")
        XCTAssertEqual(result.bytes, bytes.count)
    }

    func testEmptyRootScansToAnEmptyTree() async throws {
        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions())
        XCTAssertTrue(result.root.children.isEmpty)
        XCTAssertEqual(result.fileCount, 0)
        XCTAssertEqual(result.totalLines, 0)
    }

    func testEqualLineCountsAreBrokenByNameForAStableOrder() async throws {
        // Same line count on purpose: order must not depend on hash order.
        write("beta.txt", "1\n")
        write("alpha.txt", "1\n")
        write("gamma.txt", "1\n")

        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions())
        XCTAssertEqual(result.root.children.map(\.name), ["alpha.txt", "beta.txt", "gamma.txt"])
    }

    // MARK: - Larger tree exercises all four workers

    func testManyFilesAcrossWorkers() async throws {
        for i in 0..<40 {
            write("pkg\(i % 5)/file\(i).txt", String(repeating: "x\n", count: i + 1))
        }
        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions())
        XCTAssertEqual(result.fileCount, 40)
        // Sum of 1...40.
        XCTAssertEqual(result.totalLines, 820)
        XCTAssertEqual(result.root.fileCount, 40)
    }

    // MARK: - Progress

    func testProgressReportsEveryPhaseAndEndsAtTheTotal() async throws {
        for i in 0..<60 {
            write("pkg\(i % 3)/file\(i).txt", "x\n")
        }
        final class Sink: @unchecked Sendable {
            let lock = NSLock()
            var steps: [TreemapScanProgress] = []
            func add(_ s: TreemapScanProgress) { lock.lock(); steps.append(s); lock.unlock() }
        }
        let sink = Sink()
        let result = await TreemapScanner(rootPath: root).scan(exclusions: noExclusions()) {
            sink.add($0)
        }
        XCTAssertEqual(result.fileCount, 60)
        let steps = sink.steps
        XCTAssertEqual(steps.first, .listing)
        XCTAssertTrue(steps.contains(.checking(total: 60)))
        XCTAssertEqual(steps.last, .building)
        let reads = steps.compactMap { step -> Int? in
            if case .reading(let done, let total) = step { XCTAssertEqual(total, 60); return done }
            return nil
        }
        XCTAssertEqual(reads.first, 0)
        XCTAssertEqual(reads.max(), 60, "the last read report covers every file")
        XCTAssertEqual(reads, reads.sorted(), "done never goes backwards")
        XCTAssertNil(TreemapScanProgress.listing.fraction)
        XCTAssertEqual(TreemapScanProgress.reading(done: 30, total: 60).fraction, 0.5)
    }
}
