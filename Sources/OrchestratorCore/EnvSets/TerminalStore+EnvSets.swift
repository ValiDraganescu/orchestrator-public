import Foundation

/// Per-project env sets on the store: CRUD, the project's active set, and
/// the per-terminal choice (stamped at first spawn, switchable later).
extension TerminalStore {
    /// The variables `session` spawns with. Stamps the project's active
    /// set on a session that has never spawned. A choice naming a deleted
    /// set injects nothing.
    func stampEnvSet(on session: TerminalSession) -> [String: String] {
        if session.envSetChoice == nil {
            session.envSetChoice = EnvSetChoice(findRoot(session.projectID)?.activeEnvSetID)
            scheduleSave()
        }
        guard let id = session.envSetChoice?.setID,
              findRoot(session.projectID)?.envSet(id) != nil else { return [:] }
        return EnvSetVault.environment(id)
    }

    /// The project's active set's variables, for spawns that don't keep a
    /// choice of their own (runs: each start reads the active set).
    public func activeEnvSetEnvironment(forProjectID id: UUID) -> [String: String] {
        guard let root = findRoot(id), let setID = root.activeEnvSetID, root.envSet(setID) != nil else { return [:] }
        return EnvSetVault.environment(setID)
    }

    /// The variables a run starts with: the project's active set when the
    /// config names none (`envSet == nil`), nothing for
    /// `RunConfig.noEnvSet`, else the set of that name (case-insensitive;
    /// a name the project doesn't have injects nothing). The config's own
    /// ad hoc `env` goes on top of these (`Session.resume`).
    public func runEnvSetEnvironment(forProjectID id: UUID, envSet: String?) -> [String: String] {
        guard let envSet else { return activeEnvSetEnvironment(forProjectID: id) }
        guard envSet != RunConfig.noEnvSet, let set = findRoot(id)?.envSet(named: envSet) else { return [:] }
        return EnvSetVault.environment(set.id)
    }

    /// True when `session` is running and its set's variables changed
    /// since it started (a linked password changed, a value was edited):
    /// "Restart with Environment" picks the new values up.
    public func envSetValuesChanged(of session: TerminalSession) -> Bool {
        guard session.isRunning, session.kind != .run, let id = session.envSetChoice?.setID,
              findRoot(session.projectID)?.envSet(id) != nil else { return false }
        return session.envSetEnvironment != EnvSetVault.environment(id)
    }

    /// The set new terminals of `root` start with (nil = none). Running
    /// and already-started terminals keep theirs.
    public func setActiveEnvSet(_ id: UUID?, for root: RootProject) {
        guard root.activeEnvSetID != id else { return }
        root.activeEnvSetID = id
        scheduleSave()
    }

    @discardableResult
    public func addEnvSet(named name: String, vars: [EnvVar] = [], to root: RootProject) -> EnvSet {
        let set = EnvSet(name: Self.uniqueEnvSetName(name, existing: root.envSets.map(\.name)))
        EnvSetVault.save(set.id, name: set.name, vars: vars)
        root.envSets.append(set)
        scheduleSave()
        return set
    }

    public func renameEnvSet(_ id: UUID, to name: String, in root: RootProject) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = root.envSets.firstIndex(where: { $0.id == id }),
              root.envSets[index].name != trimmed else { return }
        let others = root.envSets.filter { $0.id != id }.map(\.name)
        root.envSets[index].name = Self.uniqueEnvSetName(trimmed, existing: others)
        // Refresh the Keychain item's label so Keychain Access names it.
        EnvSetVault.save(id, name: root.envSets[index].name, vars: EnvSetVault.vars(id))
        scheduleSave()
    }

    @discardableResult
    public func saveEnvSetVars(_ id: UUID, vars: [EnvVar], in root: RootProject) -> Bool {
        guard let set = root.envSet(id) else { return false }
        return EnvSetVault.save(id, name: set.name, vars: vars)
    }

    /// Delete a set and its Keychain item. Terminals that ran with it keep
    /// running; on their next spawn they get no set variables.
    public func deleteEnvSet(_ id: UUID, from root: RootProject) {
        root.envSets.removeAll { $0.id == id }
        if root.activeEnvSetID == id { root.activeEnvSetID = nil }
        EnvSetVault.delete(id)
        scheduleSave()
    }

    /// Run `session` with `choice` from now on, without touching any other
    /// terminal. A running terminal restarts so its process gets the new
    /// variables: an agent resumes the same conversation, a shell starts
    /// fresh in its current directory. A paused one picks it up on resume.
    public func switchEnvSet(of session: TerminalSession, to choice: EnvSetChoice) {
        guard !session.isExternal, session.kind != .run, session.envSetChoice != choice else { return }
        session.envSetChoice = choice
        scheduleSave()
        restartForEnvSet(session)
    }

    /// Restart a running terminal so its process gets its set's current
    /// values (after `envSetValuesChanged`). Same restart as a switch.
    public func restartWithCurrentEnvSet(_ session: TerminalSession) {
        guard !session.isExternal, session.kind != .run else { return }
        restartForEnvSet(session)
    }

    private func restartForEnvSet(_ session: TerminalSession) {
        guard session.isRunning || session.view != nil else { return }
        session.terminate()
        if session.isClaudeTerminal {
            // Re-armed by the restarted agent's SessionStart hook; queued
            // channel messages stay queued for it.
            grokTitlePoller.unwatch(session.id)
            session.activity = .none
        }
        wireAndResume(session)
    }

    /// The name of the set `session` runs with, nil for none.
    public func envSetName(of session: TerminalSession) -> String? {
        guard let id = session.envSetChoice?.setID else { return nil }
        return findRoot(session.projectID)?.envSet(id)?.name
    }

    /// Every project's set ids, for `EnvSetVault.warm` at boot.
    public var allEnvSetIDs: [UUID] {
        (roots + appHomeRoots).flatMap { $0.envSets.map(\.id) }
    }

    static func uniqueEnvSetName(_ proposed: String, existing: [String]) -> String {
        let base = proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "env" : proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        // "none" is how a run config says "no set" (`RunConfig.noEnvSet`).
        let taken = Set(existing.map { $0.lowercased() } + [RunConfig.noEnvSet])
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }
}
