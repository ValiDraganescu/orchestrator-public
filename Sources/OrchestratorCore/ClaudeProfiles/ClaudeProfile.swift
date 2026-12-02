import Foundation

/// A Claude Code "profile": its own `CLAUDE_CONFIG_DIR`, therefore its own
/// login (Claude Code names the Keychain item
/// `Claude Code-credentials-<sha256(dir)[:8]>`), memory, transcripts,
/// settings and `.claude.json`. Nothing is shared with the master
/// `~/.claude`, which stays the implicit default for unassigned projects
/// and for every terminal outside Orchestrator.
///
/// Profile dirs live at `~/.claude-profiles/<slug>/` — usable by hand
/// (`CLAUDE_CONFIG_DIR=~/.claude-profiles/<slug> claude`). The slug is fixed
/// at creation and never derived from the (renameable) name again: moving
/// the dir changes the Keychain item name and silently logs the profile out.
public struct ClaudeProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let slug: String

    public init(id: UUID = UUID(), name: String, slug: String) {
        self.id = id
        self.name = name
        self.slug = slug
    }

    public var configDir: String { Self.directory(forSlug: slug) }

    /// `~/.claude-profiles` — the one place profile dirs live.
    public static var profilesRoot: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude-profiles")
    }

    public static func directory(forSlug slug: String) -> String {
        (profilesRoot as NSString).appendingPathComponent(slug)
    }

    /// `alias claude-<slug>='CLAUDE_CONFIG_DIR=~/.claude-profiles/<slug> claude'`
    public var shellAlias: String {
        "alias claude-\(slug)='CLAUDE_CONFIG_DIR=~/.claude-profiles/\(slug) claude'"
    }

    /// Lowercase `[a-z0-9-]` slug for `name`, made unique against `taken`
    /// and against dirs already on disk (another app namespace — e.g. the
    /// OrchestratorTest bundle — may own a profile with the same name; two
    /// profiles must never share a dir, or they'd share a login).
    public static func makeSlug(for name: String, taken: Set<String>,
                                existsOnDisk: (String) -> Bool = { FileManager.default.fileExists(atPath: directory(forSlug: $0)) }) -> String {
        var base = ""
        var lastDash = true
        for scalar in name.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                base.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash {
                base.append("-")
                lastDash = true
            }
        }
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "profile" }
        var candidate = base
        var n = 2
        while taken.contains(candidate) || existsOnDisk(candidate) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }
}

/// Where a Claude's config lives: the profile dir, or the master `~/.claude`
/// when `configDir` is nil. Every reader of Claude Code's on-disk state
/// (transcripts under `projects/`) goes through here so a profiled session
/// is never looked up in the master dir.
public enum ClaudeHome {
    public static var master: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude")
    }

    public static func dir(configDir: String?) -> String {
        guard let configDir, !configDir.isEmpty else { return master }
        return configDir
    }

    /// `<home>/projects/<encoded-cwd>/<sessionID>.jsonl`
    public static func transcriptPath(configDir: String?, cwd: String, sessionID: String) -> String {
        let encoded = ClaudeTerminal.encodeProjectPath(cwd)
        return (dir(configDir: configDir) as NSString)
            .appendingPathComponent("projects/\(encoded)/\(sessionID).jsonl")
    }
}
