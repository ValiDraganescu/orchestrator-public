import XCTest
@testable import OrchestratorCore

@MainActor
final class PromptQueueTests: XCTestCase {

    // MARK: Rules

    private func hold(_ activity: AgentActivity, on trigger: PromptQueueTrigger = .stop,
                      running: Bool = true, paused: Bool = false, typed: Bool = false) -> PromptQueueHold? {
        PromptQueueRules.hold(trigger: trigger, activity: activity, isRunning: running,
                              paused: paused, userTypedDuringTurn: typed)
    }

    func testFinishedTurnSends() {
        XCTAssertNil(hold(.finished))
    }

    func testTurnThatAskedSomethingHolds() {
        XCTAssertEqual(hold(.needsInput(reason: "Asked you a question")), .askedSomething)
    }

    func testBackgroundWorkHolds() {
        XCTAssertEqual(hold(.background(tasks: ["Run checks"])), .backgroundWork)
    }

    func testStillWorkingHolds() {
        XCTAssertEqual(hold(.working), .busy)
    }

    func testUserTypingHoldsEvenWhenFinished() {
        XCTAssertEqual(hold(.finished, typed: true), .userTyped)
    }

    func testPausedAndNotRunningHold() {
        XCTAssertEqual(hold(.finished, paused: true), .paused)
        XCTAssertEqual(hold(.finished, running: false), .notRunning)
    }

    func testCompactionCountsAsTurnEndForAnUnpromptedAgent() {
        XCTAssertEqual(hold(.none, on: .stop), .busy)
        XCTAssertNil(hold(.none, on: .compacted))
        XCTAssertNil(hold(.finished, on: .compacted))
    }

    func testSlashCommandDetection() {
        XCTAssertTrue(QueuedPrompt(text: "/compact keep the plan").isSlashCommand)
        XCTAssertFalse(QueuedPrompt(text: "/compact\nthen fix the tests").isSlashCommand)
        XCTAssertFalse(QueuedPrompt(text: "fix /tmp handling").isSlashCommand)
    }

    // MARK: Dispatcher

    private var typed: [String] = []
    private var keystroke: TimeInterval?
    private var clock: TimeInterval = 1000

    private func makeDispatcher(_ session: TerminalSession) -> PromptQueueDispatcher {
        let d = PromptQueueDispatcher(store: nil)
        d.countdown = 3600 // never fires by itself; tests call `fire`
        d.now = { [unowned self] in clock }
        d.lastKeystroke = { [unowned self] _ in keystroke }
        d.typePrompt = { [unowned self] _, item in typed.append(item.text); return true }
        d.resolve = { $0 == session.id ? session : nil }
        return d
    }

    private func agent() -> TerminalSession {
        let s = TerminalSession(projectID: UUID(), projectSocketPath: "/tmp/x.sock", initialCwd: "/tmp", kind: .claude)
        s.setRunningForTesting(true)
        return s
    }

    private func hook(_ d: PromptQueueDispatcher, _ s: TerminalSession, _ event: AgentStateEvent) {
        let previous = s.activity
        if let next = s.activity.applying(event) { s.activity = next }
        d.agentStateChanged(s, event: event, previous: previous)
    }

    private func submit(_ d: PromptQueueDispatcher, _ s: TerminalSession) {
        hook(d, s, AgentStateEvent(hookEvent: "UserPromptSubmit"))
    }

    private func stop(_ d: PromptQueueDispatcher, _ s: TerminalSession, _ last: String = "Done. Tests pass.") {
        hook(d, s, AgentStateEvent(hookEvent: "Stop", lastAssistantMessage: last))
    }

    func testFinishedTurnStartsCountdownThenSendsHeadOnly() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("first follow-up", to: s)
        d.add("second follow-up", to: s)
        XCTAssertNil(s.promptQueueSendAt, "nothing goes out mid-turn")
        stop(d, s)
        XCTAssertNotNil(s.promptQueueSendAt)
        XCTAssertTrue(typed.isEmpty, "waits for the countdown")
        d.fire(s.id)
        XCTAssertEqual(typed, ["first follow-up"])
        XCTAssertEqual(s.promptQueue.map(\.text), ["second follow-up"])
        XCTAssertEqual(s.activity, .working)
        XCTAssertNil(s.promptQueueSendAt)
    }

    func testQuestionAtTurnEndHoldsUntilTheNextTurnEnds() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        stop(d, s, "Should I also update the docs?")
        XCTAssertNil(s.promptQueueSendAt)
        XCTAssertEqual(s.promptQueueHold, .askedSomething)
        clock += 5
        submit(d, s) // the user answered
        XCTAssertNil(s.promptQueueHold)
        stop(d, s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testUserTypingDuringTheTurnHolds() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        clock += 10
        keystroke = clock
        clock += 10
        stop(d, s)
        XCTAssertEqual(s.promptQueueHold, .userTyped)
        XCTAssertTrue(typed.isEmpty)
    }

    func testTypingBeforeTheTurnStartedDoesNotHold() {
        let s = agent()
        let d = makeDispatcher(s)
        keystroke = clock // the Enter that submitted the user's own prompt
        clock += 0.05
        submit(d, s)
        d.add("next", to: s)
        clock += 30
        stop(d, s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testTypingDuringTheCountdownHoldsAtFireTime() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        clock += 30
        stop(d, s)
        clock += 3
        keystroke = clock
        d.fire(s.id)
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(s.promptQueueHold, .userTyped)
    }

    func testInterruptedTurnHolds() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        hook(d, s, AgentStateEvent(hookEvent: "Notification", notificationType: "idle_prompt"))
        XCTAssertEqual(s.activity, .finished)
        XCTAssertEqual(s.promptQueueHold, .interrupted)
        XCTAssertNil(s.promptQueueSendAt)
    }

    func testBackgroundWorkHoldsThenNextStopSends() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        hook(d, s, AgentStateEvent(hookEvent: "Stop", lastAssistantMessage: "Running checks.",
                                   backgroundTasks: [BackgroundTask(type: "shell", description: "Run tests", command: "swift test")]))
        XCTAssertEqual(s.promptQueueHold, .backgroundWork)
        stop(d, s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testPauseCancelsTheCountdownAndResumeRestartsIt() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        stop(d, s)
        d.setPaused(true, s)
        XCTAssertNil(s.promptQueueSendAt)
        XCTAssertEqual(s.promptQueueHold, .paused)
        d.fire(s.id)
        XCTAssertTrue(typed.isEmpty)
        d.setPaused(false, s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testCancelHoldsUntilTheNextTurnEnd() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        d.add("next", to: s)
        stop(d, s)
        d.cancelCountdown(s)
        XCTAssertNil(s.promptQueueSendAt)
        XCTAssertEqual(s.promptQueueHold, .cancelled)
    }

    func testCompactionEndsTheTurn() {
        let s = agent()
        let d = makeDispatcher(s)
        d.add("/compact", to: s)
        d.add("continue with step 2", to: s)
        XCTAssertTrue(d.sendNow(s))
        XCTAssertEqual(typed, ["/compact"])
        d.compacted(s)
        // `sendNow` marked it working and no Stop came; compaction still
        // ends that turn only when the agent isn't mid-turn.
        XCTAssertEqual(s.promptQueueHold, .busy)
        s.activity = .finished
        d.compacted(s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testAddingToAnIdleAgentStartsTheCountdown() {
        let s = agent()
        let d = makeDispatcher(s)
        submit(d, s)
        stop(d, s)
        XCTAssertNil(s.promptQueueSendAt, "empty queue: nothing to count down")
        d.add("go on", to: s)
        XCTAssertNotNil(s.promptQueueSendAt)
    }

    func testEditing() {
        let s = agent()
        let d = makeDispatcher(s)
        let a = d.add("a", to: s)!
        d.add("b", to: s)
        d.add("c", to: s, atFront: true)
        XCTAssertNil(d.add("   ", to: s))
        XCTAssertEqual(s.promptQueue.map(\.text), ["c", "a", "b"])
        d.move(a.id, to: 2, in: s)
        XCTAssertEqual(s.promptQueue.map(\.text), ["c", "b", "a"])
        d.update(a.id, text: "a2", in: s)
        XCTAssertEqual(s.promptQueue.last?.text, "a2")
        d.update(a.id, text: " ", in: s)
        XCTAssertEqual(s.promptQueue.map(\.text), ["c", "b"])
        d.sendNow(s, id: s.promptQueue[1].id)
        XCTAssertEqual(typed, ["b"])
        XCTAssertEqual(s.promptQueue.map(\.text), ["c"])
    }

}
