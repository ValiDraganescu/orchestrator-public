import XCTest
@testable import OrchestratorCore

/// Pins the brief-only delivery introduced after we confirmed `claude
/// --agent <name>` loads the subagent's markdown body as the session's
/// system prompt (Claude Code subagent docs). Once the body is the system
/// prompt, re-sending it over the channel via `send_agent_message`
/// duplicates it verbatim — the wall-of-text the PM appeared to "repeat".
/// `ControlServer.briefOnlyContent` is what an identity-matched recipient
/// receives instead: the per-task placeholders alone.
///
/// We test the pure builder directly. The recipient-identity decision in
/// `sendAgentMessage` (which picks brief-only vs full-body) needs a live
/// `ControlServer` + spawned sessions and is exercised end-to-end, not here.
final class SendAgentMessageBriefTests: XCTestCase {

    /// The brief carries the caller's task payload — that is the whole point:
    /// it is the one thing the worker does NOT already have as its system
    /// prompt. Each provided placeholder's key and value must survive.
    func testBriefCarriesCallerPlaceholderPayload() {
        let brief = ControlServer.briefOnlyContent(
            placeholders: [
                (key: "MODE", value: "task-stubbing"),
                (key: "PRD_KEY", value: "PRD_15-foo"),
                (key: "TASK_DESCRIPTION", value: "Pre-flight TASK_3 (PRD_15)."),
            ],
            role: "orc-architect"
        )
        XCTAssertTrue(brief.contains("MODE: task-stubbing"))
        XCTAssertTrue(brief.contains("PRD_KEY: PRD_15-foo"))
        XCTAssertTrue(brief.contains("TASK_DESCRIPTION: Pre-flight TASK_3 (PRD_15)."))
    }

    /// The auto-injected pair is dropped from the block: the worker already
    /// knows its own role (it IS that role), and `MANAGER_ADDRESS` rides the
    /// FINAL STEP trailer the caller appends, not the brief body. Re-emitting
    /// them here would just be more noise.
    func testBriefDropsAutoInjectedRoleAndManagerAddress() {
        let brief = ControlServer.briefOnlyContent(
            placeholders: [
                (key: "MANAGER_ADDRESS", value: "pm:deadbeef"),
                (key: "ROLE", value: "orc-architect"),
                (key: "TASK_DESCRIPTION", value: "do the thing"),
            ],
            role: "orc-architect"
        )
        XCTAssertFalse(
            brief.contains("MANAGER_ADDRESS: pm:deadbeef"),
            "MANAGER_ADDRESS is carried by the trailer, not the brief block"
        )
        XCTAssertFalse(
            brief.contains("ROLE: orc-architect"),
            "the worker's role is its system prompt; no need to restate it as a placeholder line"
        )
        XCTAssertTrue(brief.contains("TASK_DESCRIPTION: do the thing"))
    }

    /// Placeholder values are emitted verbatim — same one-pass, non-recursive
    /// contract as `SubagentRenderer.render`. A stray `{{TOKEN}}` inside a
    /// value stays literal; we do not re-scan or re-substitute it.
    func testPlaceholderValuesAreEmittedVerbatim() {
        let brief = ControlServer.briefOnlyContent(
            placeholders: [(key: "TASK_DESCRIPTION", value: "see {{OTHER}} for context")],
            role: "orc-backend"
        )
        XCTAssertTrue(brief.contains("TASK_DESCRIPTION: see {{OTHER}} for context"))
    }

    /// A dispatch with no caller placeholders is degenerate but valid — the
    /// header still names the role so the message is not empty, and the
    /// trailer (appended by the caller) still tells the worker how to report.
    func testEmptyPlaceholdersProducesNonEmptyHeaderOnly() {
        let brief = ControlServer.briefOnlyContent(placeholders: [], role: "orc-qa")
        XCTAssertFalse(brief.isEmpty)
        XCTAssertTrue(brief.contains("orc-qa"))
    }

}
