import XCTest
@testable import OrchestratorShared

final class FileDiffParseTests: XCTestCase {
    func testAddedRemovedContextNumbers() {
        let text = """
        diff --git a/src/a.swift b/src/a.swift
        index 1111111..2222222 100644
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -10,6 +10,7 @@ func foo() {
             let a = 1
             let b = 2
        -    let c = a + b
        +    let c = a - b
        +    let d = c * 2
             return c
         }
         // tail

        """
        let diff = UnifiedDiff.parse(text, path: "src/a.swift")
        XCTAssertEqual(diff.path, "src/a.swift")
        XCTAssertEqual(diff.hunks.count, 1)
        let h = diff.hunks[0]
        XCTAssertEqual(h.header, "@@ -10,6 +10,7 @@ func foo() {")
        XCTAssertEqual(h.lines.count, 8)

        XCTAssertEqual(h.lines[0].kind, .context); XCTAssertEqual(h.lines[0].oldNumber, 10); XCTAssertEqual(h.lines[0].newNumber, 10)
        XCTAssertEqual(h.lines[1].kind, .context); XCTAssertEqual(h.lines[1].oldNumber, 11); XCTAssertEqual(h.lines[1].newNumber, 11)
        XCTAssertEqual(h.lines[2].kind, .removed); XCTAssertEqual(h.lines[2].oldNumber, 12); XCTAssertNil(h.lines[2].newNumber)
        XCTAssertEqual(h.lines[2].text, "    let c = a + b")
        XCTAssertEqual(h.lines[3].kind, .added); XCTAssertNil(h.lines[3].oldNumber); XCTAssertEqual(h.lines[3].newNumber, 12)
        XCTAssertEqual(h.lines[4].kind, .added); XCTAssertEqual(h.lines[4].newNumber, 13)
        XCTAssertEqual(h.lines[4].text, "    let d = c * 2")
        XCTAssertEqual(h.lines[5].kind, .context); XCTAssertEqual(h.lines[5].oldNumber, 13); XCTAssertEqual(h.lines[5].newNumber, 14)
        XCTAssertEqual(h.lines[6].kind, .context); XCTAssertEqual(h.lines[6].oldNumber, 14); XCTAssertEqual(h.lines[6].newNumber, 15)
        XCTAssertEqual(h.lines[7].kind, .context); XCTAssertEqual(h.lines[7].oldNumber, 15); XCTAssertEqual(h.lines[7].newNumber, 16)
        XCTAssertEqual(diff.commentableNewLines, [10, 11, 12, 13, 14, 15, 16])
    }

    func testMultipleHunksNewFileAndNoNewlineMarker() {
        let text = """
        diff --git a/new.txt b/new.txt
        new file mode 100644
        index 0000000..3b18e51
        --- /dev/null
        +++ b/new.txt
        @@ -0,0 +1,2 @@
        +hello
        +world
        \\ No newline at end of file
        @@ -5 +7 @@
        -x
        +y
        """
        let diff = UnifiedDiff.parse(text, path: "new.txt")
        XCTAssertEqual(diff.hunks.count, 2)
        XCTAssertEqual(diff.hunks[0].lines.map(\.newNumber), [1, 2])
        XCTAssertEqual(diff.hunks[0].lines.map(\.kind), [.added, .added])
        XCTAssertEqual(diff.hunks[1].lines[0].oldNumber, 5)
        XCTAssertEqual(diff.hunks[1].lines[1].newNumber, 7)
    }

    func testEmptyAndBinaryDiffsHaveNoHunks() {
        XCTAssertEqual(UnifiedDiff.parse("", path: "x").hunks.count, 0)
        XCTAssertEqual(UnifiedDiff.parse("Binary files a/i.png and b/i.png differ\n", path: "i.png").hunks.count, 0)
    }

    func testHunkHeaderVariants() {
        XCTAssertEqual(UnifiedDiff.parseHunkHeader("@@ -12,7 +12,8 @@ x")?.old, 12)
        XCTAssertEqual(UnifiedDiff.parseHunkHeader("@@ -12,7 +14,8 @@")?.new, 14)
        XCTAssertEqual(UnifiedDiff.parseHunkHeader("@@ -3 +3 @@")?.new, 3)
        XCTAssertNil(UnifiedDiff.parseHunkHeader("@@ garbage"))
    }

    func testSectionsAndTheLinesLeftOutAboveEachHunk() {
        let text = "@@ -10,2 +10,2 @@ func a() {\n x\n-y\n+z\n@@ -40,2 +40,3 @@\n p\n+q\n r\n"
        let diff = UnifiedDiff.parse(text, path: "a.swift")
        XCTAssertEqual(diff.hunks.map(\.section), ["func a() {", ""])
        XCTAssertEqual(diff.hiddenAbove, [9, 28], "1-9 above the first, 12-39 between them")
        XCTAssertEqual(diff.added, 2)
        XCTAssertEqual(diff.removed, 1)
        XCTAssertFalse(diff.isEmpty)
        XCTAssertEqual(diff.hunks[1].newStart, 40)
        let whole = FileDiff(path: "w", hunks: [.init(header: "whole file at the PR head", lines: [.init(kind: .context, oldNumber: 1, newNumber: 1, text: "a")])])
        XCTAssertEqual(whole.hunks[0].section, "whole file at the PR head")
        XCTAssertEqual(whole.hiddenAbove, [nil])
        XCTAssertTrue(whole.isEmpty)
    }

    func testAnUntrackedFileIsAllAdded() {
        let diff = FileDiff.allAdded("x\ny\n", path: "n.txt")
        XCTAssertEqual(diff.hunks.count, 1)
        XCTAssertEqual(diff.hunks[0].lines.map(\.newNumber), [1, 2])
        XCTAssertEqual(diff.hunks[0].lines.map(\.kind), [.added, .added])
        XCTAssertEqual(diff.hiddenAbove, [0])
        XCTAssertTrue(FileDiff.allAdded("", path: "e").hunks.isEmpty)
    }

    func testAMultiFileDiffSplitsPerFile() {
        let text = """
        diff --git a/src/a.swift b/src/a.swift
        index 1111111..2222222 100644
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -1,2 +1,2 @@
         x
        -y
        +z
        diff --git a/new file.txt b/new file.txt
        new file mode 100644
        --- /dev/null
        +++ b/new file.txt
        @@ -0,0 +1 @@
        +hello
        diff --git a/gone.txt b/gone.txt
        deleted file mode 100644
        --- a/gone.txt
        +++ /dev/null
        @@ -1 +0,0 @@
        -bye
        diff --git a/logo.png b/logo.png
        Binary files a/logo.png and b/logo.png differ

        """
        let all = UnifiedDiff.parseAll(text)
        XCTAssertEqual(Set(all.keys), ["src/a.swift", "new file.txt", "gone.txt", "logo.png"])
        XCTAssertEqual(all["src/a.swift"]?.hunks.first?.lines.map(\.kind), [.context, .removed, .added])
        XCTAssertEqual(all["new file.txt"]?.added, 1)
        XCTAssertEqual(all["gone.txt"]?.removed, 1)
        XCTAssertEqual(all["logo.png"]?.hunks.count, 0, "a binary file has no hunks")
        XCTAssertEqual(all["src/a.swift"], UnifiedDiff.parse(text.components(separatedBy: "diff --git a/new")[0], path: "src/a.swift"),
                       "a file's section parses as that file alone does")
    }
}
