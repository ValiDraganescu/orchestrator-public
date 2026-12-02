import Foundation
import OrchestratorShared

/// Entry point for `orc homework <terminal-uuid>`, the homework check's hook on `Stop` and
/// `UserPromptSubmit` (feature `homework-check`, D6). Reads the payload, sends ONE
/// `homework_check` on the project's socket, waits `HomeworkHook.wait` (3 s) at most and prints
/// the reply (`HomeworkHook.reply`). Nothing to say, the check off, no answer in time or any
/// error: it prints nothing and exits 0, and the agent goes on as if there were no hook.
func runHomework(_ rest: [String]) {
    guard let terminal = UUID(uuidString: rest.first ?? ""),
          let socketPath = OrcEnv.socketPath else { return }
    let stdin = FileHandle.standardInput.readDataToEndOfFile()
    guard let payload = HookPayload(data: stdin),
          let event = payload.eventName,
          let args = HomeworkHook.request(terminal: terminal, payload: payload) else { return }

    // The request runs on another thread so the wait can give up on an app that never answers.
    final class Box: @unchecked Sendable { var nudge: String? }
    let box = Box()
    let answered = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        if let client = try? Client(socketPath: socketPath),
           let response = try? client.request(Request(cmd: "homework_check", args: args)),
           response.ok {
            box.nudge = response.result?.str("nudge")
        }
        answered.signal()
    }
    guard answered.wait(timeout: .now() + HomeworkHook.wait) == .success,
          let reply = HomeworkHook.reply(event: event, nudge: box.nudge) else { return }
    try? FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
}
