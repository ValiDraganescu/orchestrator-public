import XCTest
@testable import OrchestratorCore

final class AgentActivityTests: XCTestCase {

    private func ev(_ e: String, type: String? = nil, tool: String? = nil, last: String? = nil) -> AgentStateEvent {
        AgentStateEvent(hookEvent: e, notificationType: type, toolName: tool, lastAssistantMessage: last)
    }

    func testTurnLifecycle() {
        var a = AgentActivity.none
        a = a.applying(ev("UserPromptSubmit"))!
        XCTAssertEqual(a, .working)
        a = a.applying(ev("PreToolUse", tool: "AskUserQuestion"))!
        XCTAssertTrue(a.needsInput)
        a = a.applying(ev("PostToolUse", tool: "AskUserQuestion"))!
        XCTAssertEqual(a, .working)
        a = a.applying(ev("Stop", last: "All done. Tests pass."))!
        XCTAssertEqual(a, .finished)
        XCTAssertTrue(a.applying(ev("Stop", last: "Should I also update the docs?"))!.needsInput)
    }

    // MARK: Background work

    private func stop(_ tasks: [BackgroundTask], last: String = "Checks are running; I'll commit once they pass.") -> AgentActivity {
        AgentActivity.working.applying(AgentStateEvent(hookEvent: "Stop", lastAssistantMessage: last, backgroundTasks: tasks))!
    }

    func testTurnEndingWithBackgroundShellsIsStillInProgress() {
        let checks = BackgroundTask(type: "shell", description: "Run checks",
                                    command: "(pnpm typecheck && pnpm test 2>&1 | tail -4 && pnpm lint && pnpm fd:test)")
        let devServer = BackgroundTask(type: "shell", description: "Start the local dev server of this branch",
                                       command: "cd /Users/me/git/acme/app-worktrees/wt-19f03544 && pnpm dev")
        XCTAssertEqual(stop([checks, devServer]), .background(tasks: ["Run checks"]),
                       "the test run is pending work; the dev server is not")
        XCTAssertEqual(stop([devServer]), .finished, "only a service left running: the work is done")
        XCTAssertEqual(stop([]), .finished)
        XCTAssertEqual(stop([BackgroundTask(type: "subagent", description: "Explore the API")]),
                       .background(tasks: ["Explore the API"]))
        XCTAssertEqual(stop([BackgroundTask(type: "monitor", description: "Watch CI")]), .finished)
        XCTAssertTrue(stop([checks], last: "Want me to also bump the version?").needsInput,
                      "a question still hands the turn to the user")
    }

    func testIdlePromptDoesNotEndBackgroundWait() {
        let waiting = AgentActivity.background(tasks: ["Run checks"])
        XCTAssertNil(waiting.applying(ev("Notification", type: "idle_prompt")))
        XCTAssertEqual(waiting.applying(ev("PostToolUse", tool: "Bash")), .working,
                       "Claude picking the results up is work again")
    }

    func testServiceHeuristic() {
        let services = [
            "pnpm dev", "npm run dev", "yarn start", "bun run preview", "next dev -p 4102", "vite preview",
            "tail -f logs/app.log", "docker compose up", "kubectl logs -f api", "python -m http.server 8000",
            "uvicorn app:main --reload", "tsc --watch", "rails s",
        ]
        for command in services {
            XCTAssertFalse(BackgroundTask(type: "shell", command: command).isPendingWork, command)
        }
        let jobs = [
            "pnpm test", "pnpm typecheck && pnpm lint", "swift build -c release", "docker compose up -d && pnpm e2e",
            "tail -4 build.log", "npm run build", "pytest -x", "make install",
        ]
        for command in jobs {
            XCTAssertTrue(BackgroundTask(type: "shell", command: command).isPendingWork, command)
        }
        XCTAssertFalse(BackgroundTask(type: "shell", description: "Start the API server").isPendingWork)
        XCTAssertTrue(BackgroundTask(type: "shell", description: "Run server unit tests").isPendingWork)
    }

    func testOtherToolsDoNotChangeStateBeforeTheyRun() {
        XCTAssertNil(AgentActivity.working.applying(ev("PreToolUse", tool: "Bash")))
    }

    func testNotifications() {
        XCTAssertTrue(AgentActivity.working.applying(ev("Notification", type: "permission_prompt"))!.needsInput)
        XCTAssertTrue(AgentActivity.working.applying(ev("Notification", type: "elicitation_dialog"))!.needsInput)
        // Interrupted turn (no Stop): idle_prompt ends `.working`…
        XCTAssertEqual(AgentActivity.working.applying(ev("Notification", type: "idle_prompt")), .finished)
        // …but never downgrades an open question.
        XCTAssertNil(AgentActivity.needsInput(reason: "q").applying(ev("Notification", type: "idle_prompt")))
        XCTAssertNil(AgentActivity.working.applying(ev("Notification", type: "auth_success")))
    }

    func testStopFailureNeedsTheUser() {
        XCTAssertTrue(AgentActivity.working.applying(ev("StopFailure"))!.needsInput)
    }

    func testQuestionDetectionLooksAtTheLastProseParagraph() {
        XCTAssertTrue(AgentActivity.endsWithQuestion("Done.\n\nWant me to commit?"))
        XCTAssertTrue(AgentActivity.endsWithQuestion("Which do you prefer — A or B? Let me know."))
        XCTAssertFalse(AgentActivity.endsWithQuestion("Was it broken? Yes.\n\nFixed and verified."))
        XCTAssertFalse(AgentActivity.endsWithQuestion("Changed:\n\n```swift\nlet x = a ? b : c\n```"))
        XCTAssertFalse(AgentActivity.endsWithQuestion("Use `foo?.bar` here."))
        XCTAssertFalse(AgentActivity.endsWithQuestion(""))
    }
}

final class StateHookMergeTests: XCTestCase {
    private let stop = "'/A/orc' agent-stop \"$ORCHESTRATOR_SESSION_ID\""
    private let state = "'/A/orc' agent-state \"$ORCHESTRATOR_SESSION_ID\""

    func testSharedEventArraysSettleAndStopRewriting() {
        var hooks: [String: Any] = [:]
        func installAll() -> Bool {
            var changed = ClaudeTerminal.mergeOrchestratorHook(&hooks, eventKey: "Stop", command: stop)
            for sub in AgentActivity.hookSubscriptions {
                changed = ClaudeTerminal.mergeStateHook(&hooks, eventKey: sub.event, matcher: sub.matcher, command: state) || changed
            }
            changed = ClaudeTerminal.mergeDenylistHook(&hooks, scriptPath: "/S/" + BashDenylistHook.scriptName) || changed
            return changed
        }
        XCTAssertTrue(installAll())
        XCTAssertFalse(installAll(), "a second install must not reshuffle and rewrite")
        XCTAssertEqual((hooks["Stop"] as? [[String: Any]])?.count, 2)
        let pre = hooks["PreToolUse"] as? [[String: Any]] ?? []
        XCTAssertEqual(pre.count, 2)
        XCTAssertTrue(pre.contains { ($0["matcher"] as? String) == "AskUserQuestion|ExitPlanMode" })
        XCTAssertFalse(ClaudeTerminal.isOrchestratorHookCommand(state), "narration merge must not prune activity hooks")
    }
}
