import XCTest
@testable import OrchestratorCore

final class CSVTableTests: XCTestCase {
    func testQuotedFieldsWithDelimitersQuotesAndLineBreaks() {
        let text = "id,name,note\n1,\"Paadi tee 3, Haabneeme\",ok\n2,\"say \"\"hi\"\"\",\"two\nlines\"\n3,plain,x\n"
        let table = CSVTable.parse(text)
        XCTAssertEqual(table.header, ["id", "name", "note"])
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows[0], ["1", "Paadi tee 3, Haabneeme", "ok"])
        XCTAssertEqual(table.rows[1], ["2", "say \"hi\"", "two\nlines"])
        XCTAssertEqual(table.rowLines, [2, 3, 5], "a row after a quoted line break starts a line later")
        XCTAssertEqual(table.columnCount, 3)
    }

    func testRaggedRowsCRLFAndNoTrailingNewline() {
        let table = CSVTable.parse("a,b\r\n1\r\n2,3,4")
        XCTAssertEqual(table.rows, [["1"], ["2", "3", "4"]])
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.value(row: 0, column: 2), "")
        XCTAssertEqual(table.rowLines, [2, 3])
    }

    func testTrailingEmptyFieldsAreKept() {
        let table = CSVTable.parse("a,b,c\nx,,\n")
        XCTAssertEqual(table.rows, [["x", "", ""]])
    }

    func testBOMIsDropped() {
        XCTAssertEqual(CSVTable.parse("\u{FEFF}a,b\n1,2").header, ["a", "b"])
    }

    func testSniffsTheDelimiter() {
        XCTAssertEqual(CSVTable.sniff("a;b;c\n1;2;3\n"), ";")
        XCTAssertEqual(CSVTable.sniff("a\tb\n1\t2\n"), "\t")
        XCTAssertEqual(CSVTable.sniff("name,city\n\"Doe; John\",Tallinn\n"), ",", "a delimiter inside quotes doesn't count")
        XCTAssertEqual(CSVTable.sniff("just one column\n"), ",")
        XCTAssertEqual(CSVTable.delimiter(forPath: "/r/data.TSV"), "\t")
        XCTAssertNil(CSVTable.delimiter(forPath: "/r/data.csv"))
    }

    func testNumericColumns() {
        let table = CSVTable.parse("n,s\n1,a\n-2.5,b\n,c\n")
        XCTAssertTrue(table.isNumeric(column: 0), "empty cells don't spoil a numeric column")
        XCTAssertFalse(table.isNumeric(column: 1))
    }

    func testSerializeQuotesWhatNeedsIt() {
        XCTAssertEqual(CSVTable.serialize([["a", "b,c", "say \"x\""]], delimiter: ","), "a,\"b,c\",\"say \"\"x\"\"\"")
        XCTAssertEqual(CSVTable.serialize([["a", "b,c"], ["1", "2"]], delimiter: "\t"), "a\tb,c\n1\t2")
    }

    func testReplacingACellKeepsEverythingElse() throws {
        let text = "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",ok\r\n2,plain,\"two\nlines\"\r\n3,short\r\n"
        let table = CSVTable.parse(text)
        XCTAssertEqual(table.replacingCell(row: 1, column: 1, with: "edited", in: text),
                       "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",ok\r\n2,edited,\"two\nlines\"\r\n3,short\r\n")
        XCTAssertEqual(table.replacingCell(row: 0, column: 1, with: "Kanuti", in: text),
                       "\u{FEFF}id,name,note\r\n1,\"Kanuti\",ok\r\n2,plain,\"two\nlines\"\r\n3,short\r\n", "a quoted field stays quoted")
        XCTAssertEqual(table.replacingCell(row: 1, column: 2, with: "one", in: text),
                       "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",ok\r\n2,plain,\"one\"\r\n3,short\r\n")
        XCTAssertEqual(table.replacingCell(row: 0, column: 2, with: "a \"b\",\nc", in: text),
                       "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",\"a \"\"b\"\",\nc\"\r\n2,plain,\"two\nlines\"\r\n3,short\r\n",
                       "a value with a delimiter, quotes and a line break gets quoted")
        XCTAssertEqual(table.replacingCell(row: 2, column: 3, with: "x", in: text),
                       "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",ok\r\n2,plain,\"two\nlines\"\r\n3,short,,x\r\n", "a short row is padded")
        // The edit round-trips through the parser.
        let edited = try XCTUnwrap(table.replacingCell(row: 0, column: 2, with: "a \"b\",\nc", in: text))
        XCTAssertEqual(CSVTable.parse(edited).rows[0], ["1", "Paadi tee 3, Haabneeme", "a \"b\",\nc"])
    }

    func testReplacingTheLastCellOfAFileWithoutANewline() {
        let text = "a,b\n1,2"
        XCTAssertEqual(CSVTable.parse(text).replacingCell(row: 0, column: 1, with: "9", in: text), "a,b\n1,9")
    }

    func testReplacingSeveralCellsInOnePass() throws {
        let text = "\u{FEFF}id,name,note\r\n1,\"Paadi tee 3, Haabneeme\",ok\r\n2,plain,\"two\nlines\"\r\n3,short\r\n"
        let table = CSVTable.parse(text)
        let edits: [(row: Int, column: Int, value: String)] = [(2, 0, "33"), (0, 1, "Kanuti"), (1, 2, "a,b"), (1, 1, "flat")]
        let batch = try XCTUnwrap(table.replacingCells(edits, in: text))
        var oneByOne = text
        for edit in edits.sorted(by: { ($0.row, $0.column) > ($1.row, $1.column) }) {
            oneByOne = try XCTUnwrap(CSVTable.parse(oneByOne).replacingCell(row: edit.row, column: edit.column, with: edit.value, in: oneByOne))
        }
        XCTAssertEqual(batch, oneByOne, "one pass splices exactly what one edit at a time would")
        XCTAssertEqual(batch, "\u{FEFF}id,name,note\r\n1,\"Kanuti\",ok\r\n2,flat,\"a,b\"\r\n33,short\r\n")
    }

    func testReplacingTwoCellsPastTheEndOfOneShortRow() throws {
        let text = "a,b,c,d\n1\n"
        let table = CSVTable.parse(text)
        let edited = try XCTUnwrap(table.replacingCells([(0, 2, "x"), (0, 3, "y")], in: text))
        XCTAssertEqual(CSVTable.parse(edited).rows[0], ["1", "", "x", "y"])
    }

    func testReplacingCellsOfTextThatMovedOnFails() {
        let table = CSVTable.parse("a\n1\n2\n")
        XCTAssertNil(table.replacingCells([(1, 0, "x")], in: "a\n"))
    }
}
