import Foundation
import XCTest
import OrchestratorShared

/// `AnyCodable` writes numbers as numbers. A value from JSONSerialization is
/// an NSNumber, and one holding 0 or 1 also casts to Bool: an article's
/// Draft.js content went to the extension as `"offset": false`, and the
/// loader failed on `styles[false].push`.
final class AnyCodableEncodingTests: XCTestCase {
    private func encode(_ value: Any) throws -> String {
        let data = try JSONEncoder().encode(AnyCodable(value))
        return String(decoding: data, as: UTF8.self)
    }

    func testNumbersFromJSONSerializationStayNumbers() throws {
        let obj = try JSONSerialization.jsonObject(with: Data(#"{"a":0,"b":1,"c":2,"d":1.5,"e":true,"f":false}"#.utf8))
        let out = try JSONSerialization.jsonObject(with: Data(try encode(obj).utf8)) as? [String: Any]
        let raw = try encode(obj)
        XCTAssertTrue(raw.contains(#""a":0"#), raw)
        XCTAssertTrue(raw.contains(#""b":1"#), raw)
        XCTAssertTrue(raw.contains(#""c":2"#), raw)
        XCTAssertTrue(raw.contains(#""d":1.5"#), raw)
        XCTAssertTrue(raw.contains(#""e":true"#), raw)
        XCTAssertTrue(raw.contains(#""f":false"#), raw)
        XCTAssertEqual(out?.count, 6)
    }

    func testSwiftValuesKeepTheirKind() throws {
        XCTAssertEqual(try encode(0), "0")
        XCTAssertEqual(try encode(1), "1")
        XCTAssertEqual(try encode(true), "true")
        XCTAssertEqual(try encode(false), "false")
        XCTAssertEqual(try encode(2.5), "2.5")
        XCTAssertEqual(try encode(["offset": 0, "length": 1] as [String: Any]).contains(#""offset":0"#), true)
    }
}
