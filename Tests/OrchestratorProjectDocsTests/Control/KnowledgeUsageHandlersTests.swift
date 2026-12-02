import XCTest
import OrchestratorCore
import OrchestratorShared
@testable import OrchestratorProjectDocs

/// The `docs_kb_*` / `docs_check` handlers record what they did (knowledge base analytics),
/// never wait for the recorder, and are unchanged without one.
@MainActor
final class KnowledgeUsageHandlersTests: XCTestCase {
    var fixture: GitFixture!
    var database: KnowledgeUsageDatabase!
    let project = UUID()
    let caller = UUID()

    override func setUp() async throws {
        fixture = try GitFixture()
        AgentDocsFolders.useStorage(fixture.root.appendingPathComponent("ready-folders.json"))
        database = try KnowledgeUsageDatabase(url: knowledgeUsageDatabaseURL(self))
        _ = try await fixture.checkout.setUp(mainCheckout: fixture.repo)
    }

    override func tearDown() async throws {
        AgentDocsFolders.useStorage(nil)
        fixture = nil
        database = nil
    }

    private func handlers(_ usage: KnowledgeUsageRecorder?) -> DatabaseCommandHandlers {
        let repo = fixture.repo.path
        let (project, caller) = (self.project, self.caller)
        return ProjectDocsControlHandlers.make(
            hooks: ProjectDocsHandlerHooks(mainCheckout: { $0 == project ? repo : nil },
                                           callerName: { $0 == caller ? " feature lead " : nil }),
            checkout: fixture.checkout, owners: FeatureOwners(directory: fixture.root.appendingPathComponent("settings")),
            settingsDirectory: fixture.root.appendingPathComponent("settings"), usage: usage)
    }

    private func call(_ handlers: DatabaseCommandHandlers, _ cmd: String, _ args: [String: Any] = [:],
                      session: UUID?? = nil) async throws -> [String: Any] {
        var wire: [String: AnyCodable] = [:]
        for (key, value) in args { wire[key] = AnyCodable(value) }
        let result = try await handlers.handle(Request(cmd: cmd, args: wire),
                                               CommandContext(projectID: project, sessionID: session ?? caller))
        return try XCTUnwrap(result?.value as? [String: Any])
    }

    /// The session of knowledge base use every test runs.
    private func useTheKnowledgeBase(_ handlers: DatabaseCommandHandlers) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        out.append(try await call(handlers, "docs_kb_new", ["slug": "deploy-rollout", "title": "Deploy rollout", "summary": "How a release reaches production.", "area": "release"]))
        out.append(try await call(handlers, "docs_kb_new", ["slug": "rollback", "title": "Rolling back a rollout", "summary": "Undo a release.", "area": "release"]))
        out.append(try await call(handlers, "docs_kb_search", ["query": "  rollout "]))
        out.append(try await call(handlers, "docs_kb_search", ["query": "zzzunknownzzz"]))
        out.append(try await call(handlers, "docs_kb_show", ["slug": "deploy-rollout"]))
        out.append(try await call(handlers, "docs_check"))
        do {
            _ = try await call(handlers, "docs_kb_show", ["slug": "nope"])
            XCTFail("a missing document is refused")
        } catch {}
        do {
            _ = try await call(handlers, "docs_kb_new", ["slug": "deploy-rollout", "title": "x", "summary": "x", "area": "x"])
            XCTFail("an existing slug is refused")
        } catch {}
        // Not knowledge base use.
        _ = try await call(handlers, "docs_info")
        _ = try await call(handlers, "docs_feature_list")
        return out
    }

    func testTheFourHandlersRecordWithTheCallersSessionAndName() async throws {
        let recorder = KnowledgeUsageRecorder(database: database)
        let results = try await useTheKnowledgeBase(handlers(recorder))
        await recorder.flush()

        let events = try database.events(project: project, since: nil)
        XCTAssertEqual(events.map(\.kind), [.write, .write, .search, .search, .open, .check])
        XCTAssertTrue(events.allSatisfy { $0.source == .tool && $0.session == caller && $0.agent == "feature lead" })
        XCTAssertEqual(events[0].slug, "deploy-rollout")
        XCTAssertEqual(events[1].slug, "rollback")

        let hits = (results[2]["hits"] as? [[String: Any]])?.compactMap { $0["slug"] as? String }
        XCTAssertEqual(Set(hits ?? []), ["deploy-rollout", "rollback"])
        XCTAssertEqual(events[2].query, "rollout")
        XCTAssertEqual(events[2].hits, hits, "the slugs returned, best first")
        XCTAssertEqual(events[2].hitCount, 2)
        XCTAssertEqual(events[3].query, "zzzunknownzzz")
        XCTAssertEqual(events[3].hits, [])
        XCTAssertEqual(events[3].hitCount, 0, "an empty search is recorded as one")

        XCTAssertEqual(events[4].slug, "deploy-rollout", "only the document that exists is an open")
        XCTAssertNil(events[5].slug)
        XCTAssertEqual(try database.agents(project: project, since: nil), [], "a docs_* call is not a hook tool call")
    }

    func testACallerThatIsNoTerminalIsRecordedWithoutASession() async throws {
        let recorder = KnowledgeUsageRecorder(database: database)
        _ = try await call(handlers(recorder), "docs_kb_search", ["query": "anything"], session: .some(nil))
        await recorder.flush()
        let events = try database.events(project: project, since: nil)
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events[0].session)
        XCTAssertEqual(events[0].agent, "")
    }

    func testWithoutARecorderTheResultsAreTheSame() async throws {
        let recorder = KnowledgeUsageRecorder(database: database)
        let recorded = try await useTheKnowledgeBase(handlers(recorder))
        await recorder.flush()

        // A second, identical project folder, with no recorder.
        let other = try GitFixture()
        _ = try await other.checkout.setUp(mainCheckout: other.repo)
        let before = fixture
        fixture = other
        let plain = try await useTheKnowledgeBase(handlers(nil))
        fixture = before

        XCTAssertEqual(recorded.count, plain.count)
        for (a, b) in zip(recorded, plain) {
            var (a, b) = (a, b)
            a["path"] = nil; b["path"] = nil   // the two folders differ
            XCTAssertEqual(NSDictionary(dictionary: a), NSDictionary(dictionary: b))
        }
        XCTAssertEqual(try database.events(project: project, since: nil).count, 6, "the second run recorded nothing")
    }

    /// contract.md → Performance: the handlers never wait for the recorder. Its queue is
    /// held inside a database write for the whole session; every call still returns.
    func testTheHandlersReturnWhileTheDatabaseIsBlocked() async throws {
        let release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "the recorder is inside a write")
        entered.assertForOverFulfill = false
        database.willWrite = {
            entered.fulfill()
            release.wait()
        }
        let recorder = KnowledgeUsageRecorder(database: database, interval: 0.01)
        let handlers = handlers(recorder)
        _ = try await call(handlers, "docs_check")
        await fulfillment(of: [entered], timeout: 5)

        let start = Date()
        _ = try await useTheKnowledgeBase(handlers)
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(took, 5, "ten docs_* calls with the database blocked took \(took)s")

        database.willWrite = nil
        release.signal()
        await recorder.flush()
        XCTAssertEqual(try database.events(project: project, since: nil).count, 7, "nothing was lost while it was blocked")
    }

    func testABrokenDatabaseNeverFailsACommand() async throws {
        struct Full: Error {}
        database.willWrite = { throw Full() }
        let recorder = KnowledgeUsageRecorder(database: database, interval: 0.01)
        let results = try await useTheKnowledgeBase(handlers(recorder))
        await recorder.flush()
        XCTAssertEqual(results.count, 6)
        XCTAssertEqual(results[2]["count"] as? Int, 2)
    }
}
