import Foundation

/// Whether an engine can start an agent in a project right now: its CLI
/// is installed and the project's profile for it is logged in. The Team
/// "+" asks which agent to start only when more than one is available.
///
/// Call from actions, not view bodies: the binary probe may resolve the
/// login-shell PATH (cached after the first terminal spawn).
public struct AgentAvailability: Equatable, Sendable {
    public var engine: AgentEngine
    public var binary: String?
    public var loggedIn: Bool
    /// The project's profile name for this engine (nil = default account).
    public var profileName: String?
    /// Account shown in the chooser ("jane@x.com"), when known.
    public var account: String?

    public var isAvailable: Bool { binary != nil && loggedIn }

    /// Why it can't start, for the "+" explanation.
    public var reason: String? {
        if binary == nil { return "\(engine.label) is not installed" }
        if !loggedIn { return "\(engine.label) is not logged in (\(profileName ?? "default") profile)" }
        return nil
    }

    @MainActor
    public static func check(_ engine: AgentEngine, for root: RootProject) -> AgentAvailability {
        let binary = engine.resolveBinary()
        switch engine {
        case .claude:
            let profile = ClaudeProfileStore.shared.profile(root.claudeProfileID)
            // The master `~/.claude` has no status probe; Claude terminals
            // have always started there unchecked. A profile is checked.
            guard let profile else {
                return AgentAvailability(engine: engine, binary: binary, loggedIn: true)
            }
            let status = ClaudeProfileStore.shared.statuses[profile.id]
            let loggedIn: Bool = {
                switch status?.state {
                case .loggedOut?: return false
                default: return true // checking / failed / unknown: don't block
                }
            }()
            return AgentAvailability(engine: engine, binary: binary, loggedIn: loggedIn,
                                     profileName: profile.name, account: status?.email)
        case .grok:
            let store = GrokProfileStore.shared
            store.refreshStatuses()
            let profile = store.resolvedProfile(choice: root.grokProfile, claudeProfileID: root.claudeProfileID)
            let status = store.status(grokHome: profile?.home)
            return AgentAvailability(engine: engine, binary: binary, loggedIn: status.loggedIn,
                                     profileName: profile?.name, account: status.email)
        }
    }

    @MainActor
    public static func checkAll(for root: RootProject) -> [AgentAvailability] {
        AgentEngine.allCases.map { check($0, for: root) }
    }
}
