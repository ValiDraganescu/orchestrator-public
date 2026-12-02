import Foundation

/// Which coding agent a Team terminal (`SessionKind.claude`) runs. The
/// kind says "agent terminal"; the engine says whose CLI boots in it.
/// Persisted on `PersistedSessionV5.engine` (nil = `.claude`).
public enum AgentEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case grok

    public var id: String { rawValue }

    /// Product name for menus and headers.
    public var label: String {
        switch self {
        case .claude: return "Claude Code"
        case .grok: return "Grok Build"
        }
    }

    public var shortLabel: String {
        switch self {
        case .claude: return "Claude"
        case .grok: return "Grok"
        }
    }

    /// The engine's CLI on this machine (filesystem probe first, then the
    /// login-shell PATH). nil = not installed.
    public func resolveBinary() -> String? {
        switch self {
        case .claude: return ClaudeBinary.resolve()
        case .grok: return GrokBinary.resolve()
        }
    }
}
