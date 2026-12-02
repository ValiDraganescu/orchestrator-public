import Foundation

/// The Assistant tab's instances: every top-level Claude session under
/// `assistantRoot` is one assistant, all homed in `AssistantHome.path()`
/// (same persona, memory and skills; each its own conversation). The one
/// on screen is the root's `navigation.selection` (persisted with the
/// root), so leaving the tab or relaunching lands on the same instance.
public extension TerminalStore {
    /// The instances in tab order (the root's children: agents an
    /// assistant spawns are its own children, never listed here).
    var assistantSessions: [TerminalSession] { assistantRoot?.children ?? [] }

    /// The instance on screen: the remembered one if it still exists, else
    /// the first. Pure read (render-safe); nil before the first visit or
    /// after the last instance closed.
    var selectedAssistant: TerminalSession? {
        guard let root = assistantRoot else { return nil }
        if let id = root.navigation.sessionID, let s = root.children.first(where: { $0.id == id }) { return s }
        return root.children.first
    }

    /// Create the assistant root (and a first instance) on first visit;
    /// afterwards returns the selected instance. Provisions the home
    /// synchronously (mkdir, one-time git init + CLAUDE.md seed, standard
    /// project init) so hooks and skills exist BEFORE the first resume
    /// boots Claude. Event / appear paths only, never a view body: it
    /// spawns `git` and does file I/O.
    @discardableResult
    func ensureAssistantSession() -> TerminalSession {
        let root = ensureAssistantRoot()
        if let session = selectedAssistant { return session }
        return addAssistantSession(to: root)
    }

    /// A new instance beside the others, selected. Event paths only.
    @discardableResult
    func newAssistantSession() -> TerminalSession {
        let root = ensureAssistantRoot()
        let session = addAssistantSession(to: root)
        selectAssistant(session)
        return session
    }

    /// Show `session` (resumed on the next tick if paused) and remember it.
    func selectAssistant(_ session: TerminalSession) {
        guard let root = assistantRoot, root.children.contains(where: { $0.id == session.id }) else { return }
        if root.navigation.sessionID != session.id {
            root.navigation.selection = .session(session.id)
            root.objectWillChange.send()
            scheduleSave()
        }
        _ = assistantSession()
    }

    /// Resume-on-access chokepoint for the Assistant tab, like
    /// `selectedSession()`: render-safe (resume deferred a runloop tick),
    /// nil until `ensureAssistantSession` has run once. Only the instance
    /// on screen is resumed; the others stay paused until shown.
    func assistantSession() -> TerminalSession? {
        guard let s = selectedAssistant else { return nil }
        if !s.isRunning {
            Task { @MainActor [weak self] in
                guard let self, !s.isRunning, self.assistantSessions.contains(where: { $0.id == s.id }) else { return }
                self.wireAndResume(s)
            }
        }
        return s
    }

    /// Close one instance (its process and its spawned agents). Selection
    /// moves to the neighbour on the left; closing the last leaves the tab
    /// empty until the next visit or "+".
    func closeAssistant(_ session: TerminalSession) {
        guard let root = assistantRoot, let index = root.children.firstIndex(where: { $0.id == session.id }) else { return }
        let wasSelected = selectedAssistant?.id == session.id
        remove(session)
        if wasSelected, !root.children.isEmpty {
            selectAssistant(root.children[max(0, index - 1)])
        }
    }

    private func ensureAssistantRoot() -> RootProject {
        let root: RootProject
        if let existing = assistantRoot {
            root = existing
        } else {
            root = RootProject(cwd: AssistantHome.path(), customTitle: "Assistant")
            assistantRoot = root
            onRootAdded?(root)
        }
        // Idempotent + additive; cheap after the first run.
        AssistantHome.provision()
        return root
    }

    private func addAssistantSession(to root: RootProject) -> TerminalSession {
        let session = TerminalSession(
            projectID: root.id,
            projectSocketPath: root.controlSocketPath,
            parent: nil,
            initialCwd: root.cwd,
            customTitle: Self.nextAssistantTitle(existing: root.children.map(\.displayTitle)),
            kind: .claude,
            narrationMode: defaultNarrationMode
        )
        root.children.append(session)
        root.objectWillChange.send()
        scheduleSave()
        return session
    }

    /// "Assistant", then "Assistant 2", "Assistant 3"… skipping taken names.
    static func nextAssistantTitle(existing: [String]) -> String {
        let taken = Set(existing)
        if !taken.contains("Assistant") { return "Assistant" }
        var n = 2
        while taken.contains("Assistant \(n)") { n += 1 }
        return "Assistant \(n)"
    }
}
