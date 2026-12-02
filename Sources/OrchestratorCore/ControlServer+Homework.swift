import Foundation
import OrchestratorShared

extension ControlServer {
    /// `homework_check` (`orc homework`, an agent's Stop or UserPromptSubmit hook). Main only
    /// looks the terminal up: a terminal of this project, an agent the app runs, its check not
    /// Off (`HomeworkCheckCall.init?`). The check runs off main and the answer is written from
    /// the connection's queue, so a busy main thread (an agent's output being drawn) never holds
    /// the hook: in the Lab a reply that went back through main waited 1.4 s for it. Nothing to
    /// say → no `nudge`, and the hook prints nothing.
    @MainActor
    func dispatchHomeworkCheck(_ req: Request, on connection: ClientConnection, received: TimeInterval) {
        let started = ProcessInfo.processInfo.systemUptime
        PerfTrace.record("cmd.main-wait", ms: (started - received) * 1000, warnMs: 250, detail: req.cmd)
        let call = homeworkCall(req, projectID: connection.projectID)
        guard let call, let checker = homeworkChecker else {
            connection.writeResponse(Response(id: req.id, ok: true, result: AnyCodable([String: Any]())))
            PerfTrace.record("cmd.\(req.cmd)", ms: (ProcessInfo.processInfo.systemUptime - started) * 1000, warnMs: 2000)
            return
        }
        let id = req.id
        Task.detached {
            let nudge = await checker(call)
            let result: [String: Any] = nudge.map { ["nudge": $0] } ?? [:]
            connection.queue.async { connection.writeResponse(Response(id: id, ok: true, result: AnyCodable(result))) }
            let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
            Task { @MainActor in PerfTrace.record("cmd.homework_check", ms: ms, warnMs: 2000) }
        }
    }

    /// The check's call for this request, nil when the terminal is not checked or the hook
    /// should stay silent (not this project's terminal, Off, a plain shell, an adopted session,
    /// a Stop already continuing, an event other than Stop / UserPromptSubmit).
    @MainActor
    func homeworkCall(_ req: Request, projectID: UUID) -> HomeworkCheckCall? {
        guard let sessionID = req.args?["session_id"]?.string.flatMap(UUID.init(uuidString:)),
              let session = findInProject(sessionID, projectID: projectID),
              let trigger = HomeworkCheckCall.Trigger(hookEvent: req.args?["event"]?.string),
              req.args?["stop_hook_active"]?.bool != true else { return nil }
        return HomeworkCheckCall(session: session, store: store, trigger: trigger,
                                 text: req.args?["text"]?.string,
                                 transcriptPath: req.args?["transcript_path"]?.string)
    }

    /// `set_homework_check { from, mode }` (MCP `homework_check_on`): an agent turns the check on
    /// for its own terminal (`on` = Always On) or hands it back to Automatic. Never Off: only the
    /// operator silences a terminal's check, from the tab's Homework Check menu.
    @MainActor
    func setHomeworkCheck(req: Request, projectID: UUID) throws -> AnyCodable? {
        guard let sid = argUUID(req, "from"), let session = findInProject(sid, projectID: projectID) else {
            throw CommandError("caller is not a terminal of this project")
        }
        let mode: HomeworkCheckOverride
        switch req.args?["mode"]?.string ?? "on" {
        case "on": mode = .alwaysOn
        case "automatic": mode = .automatic
        default: throw CommandError("mode is on or automatic")
        }
        if session.homeworkCheck == .off && mode == .alwaysOn {
            throw CommandError("the operator turned the homework check Off for this terminal; only they can turn it back on (tab menu ▸ Homework Check)")
        }
        store.setHomeworkCheck(mode, for: session)
        return AnyCodable(["homework_check": mode.rawValue])
    }
}
