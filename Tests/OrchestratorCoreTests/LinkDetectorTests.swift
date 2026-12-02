import XCTest
import OrchestratorShared
@testable import OrchestratorCore

final class LinkDetectorTests: XCTestCase {
    func testFindsWrittenAddressesOnly() {
        let line = #"see https://example.com/a?b=1&c=2, or www.apple.com. Mail mailto:me@x.io — not app.py or config.sh"#
        let links = LinkDetector.links(in: line)
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://example.com/a?b=1&c=2", "http://www.apple.com", "mailto:me@x.io"])
        XCTAssertEqual((line as NSString).substring(with: links[0].range), "https://example.com/a?b=1&c=2", "trailing comma trimmed")
    }

    func testNoAddressNoLink() {
        XCTAssertTrue(LinkDetector.links(in: "import Foundation // app.py, me@x.io, 10.0.0.1").isEmpty)
        XCTAssertTrue(LinkDetector.links(in: "file:///etc/hosts javascript:alert(1)").isEmpty, "only web and mail schemes")
    }

    func testLinkAtAnOffset() {
        let text = "a https://x.dev/p b"
        XCTAssertEqual(LinkDetector.link(in: text, at: 5)?.url.absoluteString, "https://x.dev/p")
        XCTAssertNil(LinkDetector.link(in: text, at: 0))
        XCTAssertEqual(LinkDetector.firstLink(in: "\"https://maps.google.com/?q=1\"")?.host, "maps.google.com")
    }

    func testMarkdownAutolinksBareAddresses() {
        XCTAssertEqual(MarkdownRenderer.autolink("go to https://a.dev/x now"), #"go to <a href="https://a.dev/x">https://a.dev/x</a> now"#)
        XCTAssertEqual(MarkdownRenderer.autolink("www.a.dev"), #"<a href="https://www.a.dev">www.a.dev</a>"#)
        let existing = #"<a href="https://a.dev">https://a.dev</a> and <code>https://b.dev</code>"#
        XCTAssertEqual(MarkdownRenderer.autolink(existing), existing, "links and code are left alone")
    }
}
