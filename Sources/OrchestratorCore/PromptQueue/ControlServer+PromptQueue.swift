import Foundation
import OrchestratorShared

extension ControlServer {
    /// What `queue_prompt` takes; `from` is the caller, set by `orc`.
    static let queuePromptArguments: Set<String> = ["from", "id", "text", "position"]

    /// `queue_prompt {from?, id?, text?, position?}`: add a prompt to an
    /// agent terminal's "Up next" queue (`PromptQueueDispatcher`), sent when
    /// its current turn ends. `id` is a UUID, sidebar title or
    /// `name:<8hex>` address (omitted: the caller); `position` is `end`
    /// (default) or `front`. No `text` only lists the queue. Returns the
    /// queue as it now stands. Any other argument is refused: a prompt sent
    /// as `prompt` once came back as a success listing an empty queue, and
    /// the user's words were lost without a trace (Lab, 2026-11-18).
    @MainActor
    func queuePrompt(req: Request, projectID: UUID) throws -> AnyCodable? {
        let unknown = (req.args ?? [:]).keys.filter { !Self.queuePromptArguments.contains($0) }.sorted()
        if !unknown.isEmpty {
            throw CommandError("unknown argument \(unknown.joined(separator: ", ")): queue_prompt takes id, text, position (the prompt goes in text)")
        }
        let fromSessionID = argUUID(req, "from")
        if let sid = fromSessionID, findInProject(sid, projectID: projectID) == nil {
            throw CommandError("sender not in current project")
        }
        let address = req.args?["id"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        let targetID: UUID
        if address.isEmpty || UUID(uuidString: address) == fromSessionID {
            guard let sid = fromSessionID else { throw CommandError("id required (no caller session to default to)") }
            targetID = sid
        } else {
            let resolved = try resolveAddressStrict(address, projectID: projectID, callerSessionID: fromSessionID)
            guard let only = resolved.first else { throw CommandError("no terminal matches \(address)") }
            guard resolved.count == 1 else {
                throw CommandError("\(address) matches \(resolved.count) terminals — pass a UUID or name:<8hex> address")
            }
            targetID = only
        }
        guard let target = findInProject(targetID, projectID: projectID) else {
            throw CommandError("\(address) is not a terminal in this project")
        }
        guard target.isClaudeTerminal else {
            throw CommandError("\(target.displayTitle) is a plain shell, not an agent terminal")
        }
        guard !target.isExternal else {
            throw CommandError("\(target.displayTitle) is hosted outside Orchestrator (orc adopt) — there is no PTY to type into")
        }
        let position = req.args?["position"]?.string ?? "end"
        guard position == "end" || position == "front" else {
            throw CommandError("position must be end or front")
        }
        var added: QueuedPrompt?
        if let text = req.args?["text"]?.string {
            added = store.promptQueue.add(text, to: target, atFront: position == "front")
            if added == nil { throw CommandError("text is empty") }
            Log.info("queue_prompt: target=\(targetID.uuidString.prefix(8)) from=\(fromSessionID?.uuidString.prefix(8) ?? "-") position=\(position) chars=\(added?.text.count ?? 0)")
        }
        var out: [String: Any] = [
            "terminal": Self.managerAddress(title: target.displayTitle, sessionID: targetID),
            "queue": target.promptQueue.map { ["id": $0.id.uuidString, "text": $0.text] },
            "paused": target.promptQueuePaused,
        ]
        if let added { out["added_id"] = added.id.uuidString }
        if let hold = target.promptQueueHold { out["holding"] = hold.label }
        if let at = target.promptQueueSendAt { out["sending_in_seconds"] = Int(max(0, at.timeIntervalSinceNow).rounded()) }
        return AnyCodable(out)
    }
}
