import XCTest
@testable import OrchestratorCore

final class JSONDocumentTests: XCTestCase {
    func testKeepsKeyOrderRawScalarsAndLines() throws {
        let text = "{\n  \"z\": 1.50,\n  \"a\": \"caf\\u00e9\",\n  \"list\": [true, null, 1e3]\n}"
        let root = try JSONDocument.parse(text).root
        XCTAssertEqual(root.kind, .object)
        XCTAssertEqual(root.children.map(\.key), ["z", "a", "list"])
        XCTAssertEqual(root.children[0].raw, "1.50", "a number keeps its digits")
        XCTAssertEqual(root.children[1].raw, "\"caf\\u00e9\"")
        XCTAssertEqual(root.children[1].string, "café")
        XCTAssertEqual(root.children.map(\.line), [2, 3, 4])
        XCTAssertEqual(root.children[2].children.map(\.raw), ["true", "null", "1e3"])
    }

    func testPaths() throws {
        let root = try JSONDocument.parse(#"{"users":[{"first name":"A","id":7}]}"#).root
        let user = root.children[0].children[0]
        XCTAssertEqual(root.path, "$")
        XCTAssertEqual(user.path, "$.users[0]")
        XCTAssertEqual(user.children[0].path, #"$.users[0]["first name"]"#)
        XCTAssertEqual(user.children[1].path, "$.users[0].id")
    }

    func testSurrogatePairsAndEscapes() throws {
        let root = try JSONDocument.parse(#"["😀", "a\"b\\c\n"]"#).root
        XCTAssertEqual(root.children[0].string, "😀")
        XCTAssertEqual(root.children[1].string, "a\"b\\c\n")
    }

    func testCommentsAndTrailingCommasAreTolerated() throws {
        let document = try JSONDocument.parse("{\n  // the target\n  \"target\": \"es2022\", /* x */\n  \"list\": [1, 2,],\n}\n")
        XCTAssertTrue(document.hasComments)
        XCTAssertEqual(document.root.children.map(\.key), ["target", "list"])
        XCTAssertEqual(document.root.children[1].children.count, 2)
    }

    func testErrorsSayWhere() {
        XCTAssertThrowsError(try JSONDocument.parse("{\n  \"a\": 1\n  \"b\": 2\n}")) { error in
            let parse = error as? JSONParseError
            XCTAssertEqual(parse?.line, 3)
            XCTAssertEqual(parse?.column, 3)
        }
        XCTAssertThrowsError(try JSONDocument.parse("[1, 2"))
        XCTAssertThrowsError(try JSONDocument.parse("{} x"))
        XCTAssertThrowsError(try JSONDocument.parse(""))
        XCTAssertThrowsError(try JSONDocument.parse("[01x]"))
        XCTAssertThrowsError(try JSONDocument.parse(String(repeating: "[", count: 600) + String(repeating: "]", count: 600)), "too deep, not a crash")
    }

    func testFormatChangesOnlyWhitespace() {
        let text = #"{"b":[1,2,{}],"a":{"x":"café","e":[]},"n":1.50}"# + "\n"
        let expected = """
            {
              "b": [
                1,
                2,
                {}
              ],
              "a": {
                "x": "café",
                "e": []
              },
              "n": 1.50
            }

            """
        XCTAssertEqual(try JSONFormatter.format(text).get(), expected)
        XCTAssertEqual(try JSONFormatter.minify(expected).get(), text)
        XCTAssertEqual(try JSONFormatter.format("[1]", indent: 4).get(), "[\n    1\n]", "no newline added when there was none")
    }

    func testFormatRefusesCommentsAndInvalidJSON() {
        XCTAssertEqual(JSONFormatter.format("{ // c\n}"), .failure(.hasComments))
        guard case .failure(.invalid(let error)) = JSONFormatter.format("{\"a\" 1}") else { return XCTFail("expected invalid") }
        XCTAssertEqual(error.line, 1)
    }
}
