import XCTest
@testable import OrchestratorProjectDocs

@MainActor
final class CommentDeliveryTests: XCTestCase {
    var directory: URL!
    var owners: FeatureOwners!
    var sent: [(project: UUID, session: UUID, text: String)] = []
    var live: Set<UUID> = []
    let project = UUID()
    let owner = UUID()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("orc-docs-owners-\(UUID().uuidString.prefix(8))")
        owners = FeatureOwners(directory: directory)
        sent = []
        live = [owner]
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var delivery: CommentDelivery {
        CommentDelivery(owners: owners) { [unowned self] project, session, text in
            guard self.live.contains(session) else { return false }
            self.sent.append((project, session, text))
            return true
        }
    }

    private func comment(replies: [CommentReply] = []) throws -> DocComment {
        let docs = directory.appendingPathComponent("docs-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("features/bulk-export"), withIntermediateDirectories: true)
        let store = CommentStore(docs: docs)
        var comment = try store.add(feature: "bulk-export", anchor: CommentAnchor(tab: "Decisions", label: "D4: CSV only", text: "CSV only for now"), body: "Why not XLSX?")
        for reply in replies {
            comment = try store.reply(feature: "bulk-export", id: comment.id, text: reply.body, author: reply.author)
        }
        return comment
    }

    func testTheOwnerGetsOneTaskWithTheCommentAndHowToAnswer() async throws {
        owners.set(feature: "bulk-export", session: owner, project: project)
        let outcome = await delivery.deliver(comment: try comment(), feature: "bulk-export", project: project)
        XCTAssertEqual(outcome, .sent(owner))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].session, owner)
        XCTAssertEqual(sent[0].project, project)
        let text = sent[0].text
        for needle in ["Why not XLSX?", "D4: CSV only", "bulk-export", "Comment id: c1", "CSV only for now"] {
            XCTAssertTrue(text.contains(needle), "missing \(needle) in:\n\(text)")
        }
    }

    func testAnOperatorReplyIsDeliveredWithTheCommentItAnswers() async throws {
        owners.set(feature: "bulk-export", session: owner, project: project)
        let thread = try comment(replies: [
            CommentReply(at: "", author: "feature lead", body: "CSV covers the request."),
            CommentReply(at: "", author: CommentStore.operatorAuthor, body: "Add XLSX anyway."),
        ])
        do { let outcome = await delivery.deliver(comment: thread, feature: "bulk-export", project: project); XCTAssertEqual(outcome, .sent(owner)) }
        XCTAssertTrue(sent[0].text.contains("Add XLSX anyway."))
        XCTAssertTrue(sent[0].text.contains("Why not XLSX?"))
    }

    func testNoOwnerSendsNothing() async throws {
        do { let outcome = await delivery.deliver(comment: try comment(), feature: "bulk-export", project: project); XCTAssertEqual(outcome, .noOwner) }
        XCTAssertTrue(sent.isEmpty)
    }

    func testAnOwnerWhoIsGoneSendsNothingAndIsCleared() async throws {
        owners.set(feature: "bulk-export", session: owner, project: project)
        live = []
        do { let outcome = await delivery.deliver(comment: try comment(), feature: "bulk-export", project: project); XCTAssertEqual(outcome, .ownerGone(owner)) }
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(owners.owner(feature: "bulk-export", project: project))
        do { let outcome = await delivery.deliver(comment: try comment(), feature: "bulk-export", project: project); XCTAssertEqual(outcome, .noOwner) }
    }

    func testOwnersAreKeptPerProjectInTheirOwnFile() {
        let other = UUID(), second = UUID()
        XCTAssertNil(owners.set(feature: "a", session: owner, project: project))
        XCTAssertEqual(owners.set(feature: "a", session: second, project: project), owner)
        owners.set(feature: "b", session: owner, project: project)
        XCTAssertEqual(owners.all(project: project), ["a": second, "b": owner])
        XCTAssertTrue(owners.all(project: other).isEmpty)
        XCTAssertEqual(owners.url(project: project).lastPathComponent, "\(project.uuidString)-owners.json")
        XCTAssertEqual(owners.prune(project: project) { $0 == owner }, ["b": owner])
        owners.clear(feature: "b", project: project)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owners.url(project: project).path))
    }
}
