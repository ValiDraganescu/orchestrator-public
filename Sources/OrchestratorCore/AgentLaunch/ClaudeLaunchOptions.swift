import Combine
import Foundation

/// Claude Code's permission modes (`claude --permission-mode`, 2.1.325).
/// `bypassPermissions` is launched as `--dangerously-skip-permissions`,
/// as every agent was before this became a choice.
public enum ClaudePermissionMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case bypassPermissions, auto, acceptEdits, dontAsk, plan, manual

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bypassPermissions: return "Bypass"
        case .auto: return "Auto"
        case .acceptEdits: return "Accept edits"
        case .dontAsk: return "Don't ask"
        case .plan: return "Plan"
        case .manual: return "Ask every time"
        }
    }

    public var help: String {
        switch self {
        case .bypassPermissions: return "No permission prompts (--dangerously-skip-permissions). The default."
        case .auto: return "A classifier approves safe actions and asks about the rest."
        case .acceptEdits: return "File edits go ahead; commands ask."
        case .dontAsk: return "Anything not allowed by your rules is refused instead of asked."
        case .plan: return "Claude plans and does not change anything until you approve."
        case .manual: return "Claude asks before every action that needs permission."
        }
    }

    /// What Claude Code's footer says in this mode, spaces removed (the
    /// startup chain matches ANSI-stripped output, where spaces are cursor
    /// moves): the sign that the TUI is up. Captured from Claude Code
    /// 2.1.325 for every mode, e.g. `⏵⏵ bypass permissions on`,
    /// `⏸ manual mode on`.
    public var footerNeedle: String {
        switch self {
        case .bypassPermissions: return "bypasspermissionson"
        case .auto: return "automodeon"
        case .acceptEdits: return "accepteditson"
        case .dontAsk: return "don'taskon"
        case .plan: return "planmodeon"
        case .manual: return "manualmodeon"
        }
    }
}

/// The switches of a Claude Code launch that used to be fixed: Code Mode,
/// the Orchestrator channel, the permission mode and Claude in Chrome. The
/// defaults are what every agent was launched with before, so
/// `ClaudeLaunchOptions()` gives the same command line as ever.
///
/// Each agent terminal keeps the options it started with
/// (`TerminalSession.launchOptions`, persisted), because a resume must
/// match: Claude Code refuses to resume a Code Mode session with Code Mode
/// off. The New agent popover remembers the last ones picked
/// (`ClaudeLaunchOptionsStore`).
public struct ClaudeLaunchOptions: Codable, Hashable, Sendable {
    /// Code Mode (experimental): Claude writes JavaScript that makes several
    /// tool calls in one step (`CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1`,
    /// Claude Code 2.1.323+). It can't drive Claude in Chrome, so `--chrome`
    /// is left out while it is on.
    public var codeMode: Bool
    /// `--dangerously-load-development-channels server:orchestrator`: the
    /// agent receives channel messages (tasks, `send_agent_message`,
    /// results). Off, nobody can message it.
    public var channels: Bool
    public var permissionMode: ClaudePermissionMode
    /// `--chrome`.
    public var chrome: Bool

    public init(codeMode: Bool = false, channels: Bool = true,
                permissionMode: ClaudePermissionMode = .bypassPermissions, chrome: Bool = true) {
        self.codeMode = codeMode
        self.channels = channels
        self.permissionMode = permissionMode
        self.chrome = chrome
    }

    /// Every field optional on decode, so an entry written by another build
    /// (a field added or dropped later) still reads, with the defaults
    /// filling the gaps; a permission mode this build doesn't know reads as
    /// the default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ClaudeLaunchOptions()
        codeMode = (try? c.decodeIfPresent(Bool.self, forKey: .codeMode)) ?? fallback.codeMode
        channels = (try? c.decodeIfPresent(Bool.self, forKey: .channels)) ?? fallback.channels
        permissionMode = (try? c.decodeIfPresent(ClaudePermissionMode.self, forKey: .permissionMode)) ?? fallback.permissionMode
        chrome = (try? c.decodeIfPresent(Bool.self, forKey: .chrome)) ?? fallback.chrome
    }

    /// What every agent launched with before these were options.
    public static let standard = ClaudeLaunchOptions()

    public var isStandard: Bool { self == .standard }

    /// The options a launch on `model` really gets. A local model
    /// (`LocalModels`) runs without channels (Claude Code 2.1.337 ignores
    /// the flag off Anthropic's API: "Channels are not currently
    /// available"; messages are then typed into the prompt, `TypedInbox`),
    /// without Code Mode (it needs Anthropic's API) and without Chrome.
    /// The permission mode stays as picked.
    public func fitted(toModel model: String?) -> ClaudeLaunchOptions {
        guard LocalModels.named(model) != nil else { return self }
        var out = self
        out.codeMode = false
        out.channels = false
        out.chrome = false
        return out
    }

    /// Claude in Chrome as launched: off while Code Mode is on.
    public var usesChrome: Bool { chrome && !codeMode }

    /// The flags, in the order the launch command always had them.
    public var flags: [String] {
        var out: [String] = []
        if channels { out += ["--dangerously-load-development-channels", "server:orchestrator"] }
        switch permissionMode {
        case .bypassPermissions: out.append("--dangerously-skip-permissions")
        default: out += ["--permission-mode", permissionMode.rawValue]
        }
        if usesChrome { out.append("--chrome") }
        return out
    }

    /// Inline `env` assignments for the launch command.
    public var environment: [String] {
        codeMode ? ["CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1"] : []
    }

    /// One line for a tooltip or a log: only what differs from the default.
    public var summary: String {
        var parts: [String] = []
        if codeMode { parts.append("Code Mode") }
        if !channels { parts.append("no channels") }
        if permissionMode != .bypassPermissions { parts.append(permissionMode.label.lowercased() + " permissions") }
        if !usesChrome { parts.append("no Chrome") }
        return parts.isEmpty ? "default options" : parts.joined(separator: " \u{00B7} ")
    }
}

/// The options the New agent popover shows and every agent the operator
/// starts uses: the last ones picked, kept in `UserDefaults` (per bundle,
/// like the launch recents). Workers spawned by other agents, PR reviewers
/// and `orc adopt` don't read it: they launch with `.standard`.
@MainActor
public final class ClaudeLaunchOptionsStore: ObservableObject {
    public static let shared = ClaudeLaunchOptionsStore()
    static let key = "agentLaunch.claudeOptions"

    @Published public var options: ClaudeLaunchOptions {
        didSet {
            guard options != oldValue, let data = try? JSONEncoder().encode(options) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        options = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ClaudeLaunchOptions.self, from: $0) } ?? .standard
    }
}
