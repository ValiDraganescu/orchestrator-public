import Foundation

/// Engine-aware agent plumbing on the store: Grok profiles per project,
/// the first-prompt hand-off, and relaunching an agent on the other engine.
extension TerminalStore {
    /// `GROK_HOME` for Grok agents launched in this project (nil = `~/.grok`).
    public func grokHome(forProjectID id: UUID) -> String? {
        guard let root = findRoot(id) else { return nil }
        return GrokProfileStore.shared.grokHome(choice: root.grokProfile, claudeProfileID: root.claudeProfileID)
    }

    /// Assign the project's Grok account. Affects the next spawn only.
    public func setGrokProfile(_ choice: GrokProfileChoice, for root: RootProject) {
        guard root.grokProfile != choice else { return }
        root.grokProfile = choice
        scheduleSave()
    }

    /// Move every project pinned to `profileID` back to "follow Claude" —
    /// run before the profile is deleted.
    public func clearGrokProfile(_ profileID: UUID) {
        for root in roots + appHomeRoots where root.grokProfile == .profile(profileID) {
            root.grokProfile = .followClaude
        }
        scheduleSave()
    }

    /// Type `prompt` into the agent once its prompt is ready (Claude: the
    /// TUI-ready matcher; Grok: the SessionStart hook). Set before resume.
    func armFirstPrompt(_ prompt: String?, on session: TerminalSession) {
        guard let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return }
        let previous = session.claudeReadyHandler
        session.claudeReadyHandler = { [weak session] in
            previous?()
            // Busy from now: queued channel messages (TypedInbox) wait for
            // this turn instead of being typed ahead of the prompt.
            session?.activity = .working
            // A beat for the TUI to settle after the ready signal.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
                session?.view?.feedInput(prompt, submit: true)
            }
        }
    }

    /// Tell the Up next queue when this agent's prompt is ready, so a prompt
    /// queued for an agent that has never finished a turn goes in (it waited
    /// for a Stop that never came: found in the Lab, 2026-11-18). Chained
    /// after any first prompt, which makes the agent busy first. Only when a
    /// process is about to start: a handler left on a running agent would
    /// hold `TypedInbox` and the queue forever.
    func armPromptQueueOnReady(_ session: TerminalSession) {
        guard session.isClaudeTerminal, !session.isExternal, session.view == nil else { return }
        promptQueue.agentStarting(session)
        let previous = session.claudeReadyHandler
        session.claudeReadyHandler = { [weak self, weak session] in
            previous?()
            guard let self, let session else { return }
            self.promptQueue.agentReady(session)
        }
    }

    /// Restart an agent terminal on `engine`: kill its process and start a
    /// fresh conversation in the same cwd, keeping its name, place, preset
    /// and worktree. Model and effort are engine-specific, so they reset.
    public func relaunch(_ session: TerminalSession, on engine: AgentEngine) {
        guard session.isClaudeTerminal, !session.isExternal, session.engine != engine else { return }
        session.terminate()
        grokTitlePoller.unwatch(session.id)
        typedInbox.forget(session.id)
        session.engine = engine
        session.claudeSessionID = nil
        session.model = nil
        session.effort = nil
        session.activity = .none
        wireAndResume(session)
        scheduleSave()
    }
}
