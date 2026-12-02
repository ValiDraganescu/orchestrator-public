import Foundation

extension TerminalSession {
    /// Grok counterpart of `scheduleClaudeStartup`: write the terminal's
    /// agent file, then feed `grok …` into the fresh shell. With `--trust`
    /// Grok shows no startup dialog, so there is no matcher chain; the
    /// ready signal is the SessionStart hook (`agentDidStart`), with a
    /// fallback timer in case hooks are broken.
    func scheduleGrokStartup(view: TerminalHostView, cwd: String) {
        cancelClaudeStartup()
        view.cancelAllExpect()
        agentPromptReady = false

        let start = GrokTerminal.start(persistedID: claudeSessionID, forkFrom: forkFromClaudeSessionID, grokHome: grokHome)
        forkFromClaudeSessionID = nil
        // The id is ours from the first spawn on (`-s`), so resume and the
        // rename mirror never wait for a hook to learn it.
        switch start {
        case .new(let id), .fork(_, let id): claudeSessionID = id
        case .resume: break
        }

        let grokCmd: String
        do {
            let agentFile = try GrokTerminal.writeAgentFile(terminalID: id, projectDir: cwd, preset: agent)
            grokCmd = GrokTerminal.launchCommand(
                grokPath: AgentEngine.grok.resolveBinary() ?? "grok",
                start: start,
                agentFile: agentFile,
                model: model,
                effort: effort,
                rules: ClaudeTerminal.readPromptExtension(at: cwd),
                grokHome: grokHome,
                docsFolder: AgentDocsFolders.launchFolder(projectID: projectID, session: id))
        } catch {
            Log.info("Session.scheduleGrokStartup: agent file write failed: \(error)")
            view.feed(text: "Orchestrator: could not write the Grok agent file (\(error)).\r\n")
            return
        }
        let cmd: String = {
            if let prefix = startupCommandPrefix, !prefix.isEmpty { return "\(prefix) && \(grokCmd)" }
            return grokCmd
        }()
        Log.info("Session.scheduleGrokStartup: cwd=\(cwd) start=\(start) cmdLen=\(cmd.count)")

        let run = DispatchWorkItem { [weak view] in view?.send(txt: cmd + "\n") }
        claudeStartupWorkItems.append(run)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: run)

        // An install prefix can take minutes; the hook will still arrive.
        if startupCommandPrefix?.isEmpty != false {
            let fallback = DispatchWorkItem { [weak self] in
                guard let self, !self.agentPromptReady else { return }
                Log.info("grok SessionStart hook did not arrive within 20s; firing ready handler anyway")
                self.agentDidStart()
            }
            claudeStartupWorkItems.append(fallback)
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(20), execute: fallback)
        }
    }

    /// The agent's prompt accepts input: fire the one-shot ready handler.
    /// Called by the store when a Grok SessionStart hook lands (Claude's
    /// ready signal is the TUI-ready matcher in `scheduleClaudeStartup`).
    public func agentDidStart() {
        agentPromptReady = true
        guard let handler = claudeReadyHandler else { return }
        claudeReadyHandler = nil
        handler()
    }
}
