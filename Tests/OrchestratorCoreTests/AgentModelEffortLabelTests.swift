import XCTest
@testable import OrchestratorCore

final class AgentModelEffortLabelTests: XCTestCase {
    typealias L = AgentModelEffortLabel

    func testNothingSetReadsOneQuietDefault() {
        XCTAssertEqual(L.parts(model: nil, effort: nil), [L.Part("default", isDefault: true)])
        XCTAssertEqual(L.parts(model: "", effort: "  "), [L.Part("default", isDefault: true)])
    }

    func testModelOnlyShowsJustTheModel() {
        XCTAssertEqual(L.parts(model: "opus", effort: nil), [L.Part("opus")])
    }

    func testEffortOnlyKeepsADefaultModelChipFirst() {
        XCTAssertEqual(L.parts(model: nil, effort: "high"),
                       [L.Part("default", isDefault: true), L.Part("high")])
    }

    func testBothSet() {
        XCTAssertEqual(L.parts(model: "claude-sonnet-4-5", effort: "XHigh"),
                       [L.Part("sonnet 4.5"), L.Part("xhigh")])
    }

    func testShortModel() {
        XCTAssertEqual(L.shortModel("opus"), "opus")
        XCTAssertEqual(L.shortModel("sonnet[1m]"), "sonnet[1m]")
        XCTAssertEqual(L.shortModel("claude-opus-4-8"), "opus 4.8")
        XCTAssertEqual(L.shortModel("claude-haiku-4-5-20251001"), "haiku 4.5")
        XCTAssertEqual(L.shortModel("claude-opus-4"), "opus 4")
        XCTAssertEqual(L.shortModel("grok-4.7-build-fast"), "grok-4.7-build-fast")
        XCTAssertEqual(L.shortModel(" Claude-Fable "), "fable")
    }

    func testHelpSaysWhereAnUnsetKnobComesFrom() {
        XCTAssertEqual(L.help(model: "opus", effort: nil, agentFile: "orc-reviewer", engine: .claude),
                       "Model: opus\nEffort: the orc-reviewer agent file, else Claude Code's default")
        XCTAssertEqual(L.help(model: nil, effort: "low", agentFile: nil, engine: .grok),
                       "Model: Grok Build's default\nEffort: low")
    }
}
