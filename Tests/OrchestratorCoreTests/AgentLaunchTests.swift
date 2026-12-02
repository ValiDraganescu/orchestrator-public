import XCTest
@testable import OrchestratorCore

final class AgentLaunchTests: XCTestCase {
    private func claude(_ model: String?, _ effort: String?, agent: String? = nil) -> AgentLaunchConfig {
        AgentLaunchConfig(engine: .claude, model: model, effort: effort, agent: agent)
    }

    // MARK: Catalogue

    func testDefaultsAreAmongTheChoices() {
        for engine in AgentEngine.allCases {
            let d = AgentLaunchCatalog.defaults(engine)
            XCTAssertTrue(AgentLaunchCatalog.models(engine).contains(d.model!), "\(engine)")
            XCTAssertTrue(AgentLaunchCatalog.efforts(engine, model: d.model).contains(d.effort!), "\(engine)")
        }
    }

    func testChoicesKeepAnUnlistedCurrentValue() {
        XCTAssertEqual(AgentLaunchCatalog.choices(["opus"], keeping: "claude-opus-4-8"), ["opus", "claude-opus-4-8"])
        XCTAssertEqual(AgentLaunchCatalog.choices(["opus"], keeping: "opus"), ["opus"])
        XCTAssertEqual(AgentLaunchCatalog.choices(["opus"], keeping: ""), ["opus"])
    }

    func testFittedDropsAnEffortTheModelDoesNotTake() {
        let fitted = AgentLaunchCatalog.fitted(AgentLaunchConfig(engine: .grok, model: "grok-4.5", effort: "xhigh"))
        XCTAssertEqual(fitted.effort, "high")
        let kept = AgentLaunchCatalog.fitted(AgentLaunchConfig(engine: .grok, model: "grok-4.7", effort: "xhigh"))
        XCTAssertEqual(kept.effort, "xhigh")
    }

    func testAgentFileValues() {
        let file = """
        ---
        name: reviewer
        description: Reviews
        model: "sonnet"
        effort: High
        ---
        body model: opus
        """
        let values = AgentLaunchCatalog.agentFileValues(file)
        XCTAssertEqual(values.model, "sonnet")
        XCTAssertEqual(values.effort, "high")
        XCTAssertNil(AgentLaunchCatalog.agentFileValues("---\nname: x\nmodel: inherit\n---\n").model)
        XCTAssertNil(AgentLaunchCatalog.agentFileValues("no frontmatter\nmodel: opus").model)
    }

    // MARK: Config

    func testConfigNormalizes() {
        let config = AgentLaunchConfig(engine: .claude, model: "  opus ", effort: "MEDIUM", agent: "")
        XCTAssertEqual(config, claude("opus", "medium"))
        XCTAssertNil(AgentLaunchConfig(engine: .claude, model: "", effort: " ").model)
    }

    // MARK: Recents

    func testRecordingPutsTheNewestFirst() {
        var list: [AgentLaunchConfig] = []
        list = AgentLaunchRecents.recording(claude("opus", "medium"), into: list)
        list = AgentLaunchRecents.recording(claude("sonnet", "high"), into: list)
        XCTAssertEqual(list, [claude("sonnet", "high"), claude("opus", "medium")])
    }

    func testRecordingAnExistingConfigMovesItToTheFront() {
        let list = [claude("sonnet", "high"), claude("opus", "medium"), claude("haiku", "low")]
        XCTAssertEqual(AgentLaunchRecents.recording(claude("opus", "medium"), into: list),
                       [claude("opus", "medium"), claude("sonnet", "high"), claude("haiku", "low")])
    }

    func testRecordingDedupesOnTheNormalizedConfig() {
        let list = [claude("opus", "medium")]
        let out = AgentLaunchRecents.recording(AgentLaunchConfig(engine: .claude, model: " opus", effort: "Medium"), into: list)
        XCTAssertEqual(out, [claude("opus", "medium")])
    }

    func testAgentNameAndEngineMakeDistinctConfigs() {
        var list: [AgentLaunchConfig] = []
        list = AgentLaunchRecents.recording(claude("opus", "medium"), into: list)
        list = AgentLaunchRecents.recording(claude("opus", "medium", agent: "pm"), into: list)
        XCTAssertEqual(list.count, 2)
        list = AgentLaunchRecents.recording(AgentLaunchConfig(engine: .grok, model: "opus", effort: "medium"), into: list)
        XCTAssertEqual(list.count, 3)
    }

    func testRecordingKeepsThree() {
        var list: [AgentLaunchConfig] = []
        for effort in ["low", "medium", "high", "xhigh", "max"] {
            list = AgentLaunchRecents.recording(claude("opus", effort), into: list)
        }
        XCTAssertEqual(list, [claude("opus", "max"), claude("opus", "xhigh"), claude("opus", "high")])
    }

    func testQuickStartUsesTheLastPlainConfigOnTheEngine() {
        let list = [claude("sonnet", "high", agent: "pm"), AgentLaunchConfig(engine: .grok, model: "grok-4.6", effort: "low"),
                    claude("haiku", "low")]
        XCTAssertEqual(AgentLaunchRecents.quickStart(.claude, recents: list), claude("haiku", "low"))
        XCTAssertEqual(AgentLaunchRecents.quickStart(.grok, recents: list).model, "grok-4.6")
        XCTAssertEqual(AgentLaunchRecents.quickStart(.claude, recents: []), claude("opus", "medium"))
    }

    func testDecodeSkipsEntriesItCannotRead() throws {
        let json = #"[{"engine":"claude","model":"opus","effort":"medium"},{"engine":"gemini","model":"x"}]"#
        XCTAssertEqual(AgentLaunchRecents.decode(Data(json.utf8)), [claude("opus", "medium")])
        XCTAssertEqual(AgentLaunchRecents.decode(Data("garbage".utf8)), [])
        XCTAssertEqual(AgentLaunchRecents.decode(nil), [])
    }

    @MainActor
    func testStorePersistsAcrossInstances() throws {
        let suite = "AgentLaunchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AgentLaunchRecentsStore(defaults: defaults)
        XCTAssertEqual(store.recents, [])
        store.record(claude("opus", "medium"))
        store.record(claude("sonnet", "high", agent: "pm"))
        store.record(AgentLaunchConfig(engine: .grok, model: "grok-4.7", effort: "high"))
        store.record(claude("opus", "medium"))

        let reloaded = AgentLaunchRecentsStore(defaults: defaults)
        XCTAssertEqual(reloaded.recents, [
            claude("opus", "medium"),
            AgentLaunchConfig(engine: .grok, model: "grok-4.7", effort: "high"),
            claude("sonnet", "high", agent: "pm"),
        ])
        XCTAssertEqual(reloaded.quickStart(.claude), claude("opus", "medium"))
    }
}
