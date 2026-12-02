import XCTest
@testable import OrchestratorProjectDocs

final class CommentStoreTests: XCTestCase {
    // A file as the Node app wrote it: two-space indent, keys in its order, a field this
    // model doesn't know, an escaped quote, a line break, and text outside ASCII.
    private let existing = """
    {
      "comments": [
        {
          "id": "c1",
          "at": "2026-11-07T23:07:51.461Z",
          "author": "you",
          "anchor": {
            "tab": "decisions",
            "label": "Decisions › D18: Spikes before the build › \\"Choice: T0 measures…\\"",
            "heading": "d18",
            "text": "Choice: T0 measures four facts"
          },
          "body": "why are we not reusing\\nthe same encryption? ✓ a/b \\\\ tab\\there \\u0001",
          "status": "resolved",
          "replies": [
            {
              "at": "2026-11-07T23:08:31.883Z",
              "author": "Claude",
              "body": "Good call."
            }
          ]
        },
        {
          "id": "c4",
          "at": "2026-11-08T08:00:00.000Z",
          "author": "you",
          "anchor": {},
          "body": "open one",
          "status": "open",
          "replies": [],
          "extra": {
            "n": 1.50,
            "flag": true,
            "none": null,
            "list": [
              1,
              "two"
            ]
          }
        }
      ]
    }

    """

    private func fixture() -> (DocsFixture, CommentStore) {
        let fixture = DocsFixture(self)
        fixture.put("features/demo/feature.md", "# Demo\n")
        return (fixture, CommentStore(docs: fixture.docs))
    }

    private let now = Date(timeIntervalSince1970: 1_794_000_000.4567)

    func testAMissingOrBrokenFileHasNoComments() throws {
        let (fixture, store) = fixture()
        XCTAssertEqual(try store.list(feature: "demo"), [])
        fixture.put("features/demo/comments.json", "{ not json")
        XCTAssertEqual(try store.list(feature: "demo"), [])
        fixture.put("features/demo/comments.json", "{\"comments\": 3}")
        XCTAssertEqual(try store.list(feature: "demo"), [])
        XCTAssertThrowsError(try store.list(feature: "nope")) { XCTAssertEqual($0 as? DocsModelError, .noFeature("nope")) }
        XCTAssertThrowsError(try store.list(feature: "../demo")) { XCTAssertEqual($0 as? DocsModelError, .invalidFeatureID("../demo")) }
    }

    func testAnExistingFileReadsIntoTheModel() throws {
        let (fixture, store) = fixture()
        fixture.put("features/demo/comments.json", existing)
        let comments = try store.list(feature: "demo")
        XCTAssertEqual(comments.map(\.id), ["c1", "c4"])
        let first = comments[0]
        XCTAssertEqual(first.anchor, CommentAnchor(tab: "decisions", label: "Decisions › D18: Spikes before the build › \"Choice: T0 measures…\"", heading: "d18", text: "Choice: T0 measures four facts"))
        XCTAssertEqual(first.body, "why are we not reusing\nthe same encryption? ✓ a/b \\ tab\there \u{01}")
        XCTAssertEqual(first.status, .resolved)
        XCTAssertEqual(first.replies, [CommentReply(at: "2026-11-07T23:08:31.883Z", author: "Claude", body: "Good call.")])
        XCTAssertEqual(first.date.map(CommentStore.stamp), "2026-11-07T23:07:51.461Z")
        XCTAssertTrue(first.isFromOperator)
        XCTAssertFalse(first.replies[0].isFromOperator)
        XCTAssertFalse(first.isWaitingForAgent)
        XCTAssertTrue(comments[1].isWaitingForAgent)
        XCTAssertEqual(comments[1].anchor.summary, "feature")
        XCTAssertEqual(first.anchor.summary, first.anchor.label)
        XCTAssertEqual(try store.list(feature: "demo", openOnly: true).map(\.id), ["c4"])
    }

    func testAnExistingFileRoundTripsByteForByte() throws {
        let (fixture, store) = fixture()
        fixture.put("features/demo/comments.json", existing)
        // Resolve what is resolved already: the file is rewritten, and nothing may change.
        try store.resolve(feature: "demo", id: "c1")
        XCTAssertEqual(fixture.read("features/demo/comments.json"), existing)
        try store.reopen(feature: "demo", id: "c4")
        XCTAssertEqual(fixture.read("features/demo/comments.json"), existing)
    }

    func testAddWritesTheNodeShape() throws {
        let (fixture, store) = fixture()
        let comment = try store.add(feature: "demo", anchor: CommentAnchor(tab: "design", label: "Design › Header", screen: "01-screen.html", selector: "header > h1"), body: "  Too \"big\"?\n", now: now)
        XCTAssertEqual([comment.id, comment.author, comment.body, comment.at], ["c1", "you", "Too \"big\"?", "2026-11-06T21:20:00.456Z"])
        XCTAssertEqual(fixture.read("features/demo/comments.json"), """
        {
          "comments": [
            {
              "id": "c1",
              "at": "2026-11-06T21:20:00.456Z",
              "author": "you",
              "anchor": {
                "tab": "design",
                "label": "Design › Header",
                "screen": "01-screen.html",
                "selector": "header > h1"
              },
              "body": "Too \\"big\\"?",
              "status": "open",
              "replies": []
            }
          ]
        }

        """)
        XCTAssertEqual(try store.list(feature: "demo"), [comment])
    }

    func testIDsCountUpFromTheHighestAndAnchorFieldsAreClipped() throws {
        let (fixture, store) = fixture()
        fixture.put("features/demo/comments.json", existing)
        let added = try store.add(feature: "demo", anchor: CommentAnchor(tab: String(repeating: "t", count: 100), text: String(repeating: "x", count: 400)), body: "next")
        XCTAssertEqual(added.id, "c5")
        XCTAssertEqual([added.anchor.tab?.count, added.anchor.text?.count], [80, 300])
        XCTAssertNil(added.anchor.label)
        try store.delete(feature: "demo", id: "c5")
        XCTAssertEqual(fixture.read("features/demo/comments.json"), existing)
        XCTAssertEqual(try store.add(feature: "demo", body: "again").id, "c5")
    }

    func testAnEmptyOrTooLongCommentIsRefused() throws {
        let (fixture, store) = fixture()
        XCTAssertThrowsError(try store.add(feature: "demo", body: " \n ")) { XCTAssertEqual($0 as? DocsModelError, .emptyBody) }
        XCTAssertThrowsError(try store.add(feature: "demo", body: String(repeating: "a", count: 4001))) { XCTAssertEqual($0 as? DocsModelError, .bodyTooLong) }
        XCTAssertFalse(fixture.exists("features/demo/comments.json"))
        XCTAssertEqual(try store.add(feature: "demo", body: String(repeating: "a", count: 4000)).body.count, 4000)
    }

    func testReplyResolveReopenDelete() throws {
        let (fixture, store) = fixture()
        fixture.put("features/demo/comments.json", existing)
        let replied = try store.reply(feature: "demo", id: "c4", text: " On it. ", now: now)
        XCTAssertEqual(replied.replies, [CommentReply(at: "2026-11-06T21:20:00.456Z", author: "Claude", body: "On it.")])
        XCTAssertEqual(replied.status, .open)
        XCTAssertFalse(replied.isWaitingForAgent)

        let operatorReply = try store.reply(feature: "demo", id: "c4", text: "And?", author: CommentStore.operatorAuthor)
        XCTAssertTrue(operatorReply.isWaitingForAgent)
        XCTAssertEqual(operatorReply.replies.map(\.author), ["Claude", "you"])

        let done = try store.reply(feature: "demo", id: "c4", text: String(repeating: "b", count: 4100), author: "orc-worker", resolve: true)
        XCTAssertEqual(done.status, .resolved)
        XCTAssertEqual(done.replies.last?.body.count, 4000)
        XCTAssertEqual(try store.list(feature: "demo", openOnly: true), [])

        XCTAssertEqual(try store.reopen(feature: "demo", id: "c1").status, .open)
        XCTAssertEqual(try store.list(feature: "demo", openOnly: true).map(\.id), ["c1"])
        XCTAssertEqual(try store.resolve(feature: "demo", id: "c1").status, .resolved)

        XCTAssertThrowsError(try store.reply(feature: "demo", id: "c4", text: "  ")) { XCTAssertEqual($0 as? DocsModelError, .emptyBody) }
        XCTAssertThrowsError(try store.reply(feature: "demo", id: "c9", text: "x")) { XCTAssertEqual($0 as? DocsModelError, .noComment(feature: "demo", id: "c9")) }
        XCTAssertThrowsError(try store.resolve(feature: "demo", id: "c9"))
        XCTAssertThrowsError(try store.delete(feature: "demo", id: "c9"))

        try store.delete(feature: "demo", id: "c4")
        XCTAssertEqual(try store.list(feature: "demo").map(\.id), ["c1"])
        // The unknown field of c4 went with it; c1 is still as the Node app wrote it.
        let text = try XCTUnwrap(fixture.read("features/demo/comments.json"))
        XCTAssertTrue(text.contains("\"label\": \"Decisions › D18: Spikes before the build › \\\"Choice: T0 measures…\\\"\","))
        XCTAssertTrue(text.hasSuffix("  ]\n}\n"))
    }

    func testUnknownFieldsSurviveAChange() throws {
        let (fixture, store) = fixture()
        fixture.put("features/demo/comments.json", existing)
        try store.reply(feature: "demo", id: "c4", text: "ok", now: now)
        let text = try XCTUnwrap(fixture.read("features/demo/comments.json"))
        XCTAssertTrue(text.contains("""
              "replies": [
                {
                  "at": "2026-11-06T21:20:00.456Z",
                  "author": "Claude",
                  "body": "ok"
                }
              ],
              "extra": {
                "n": 1.50,
                "flag": true,
                "none": null,
                "list": [
                  1,
                  "two"
                ]
              }
        """), text)
    }

    func testOrderedJSON() {
        XCTAssertEqual(OrderedJSON.parse(" {\"a\":[],\"b\":{},\"c\":\"\\ud83d\\ude00 \\u00e9\\/\",\"a\":-1e3} ")?.printed(), "{\n  \"a\": -1e3,\n  \"b\": {},\n  \"c\": \"😀 é/\"\n}")
        for bad in ["", "{", "[1,]", "{\"a\" 1}", "\"open", "tru", "1 2", "{\"a\":1,}"] { XCTAssertNil(OrderedJSON.parse(bad), bad) }
    }
}
