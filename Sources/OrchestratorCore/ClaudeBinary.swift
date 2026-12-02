import Foundation

/// Where the `claude` CLI lives, for one-shot `claude -p` runs from the
/// app (the bridge's handwriting OCR fallback, note titles). The app is
/// launched with launchd's bare PATH, so this probes well-known install
/// locations first (subprocess-free), then the login-shell PATH — same
/// philosophy as `Worktrees.resolveGitURL`.
public enum ClaudeBinary {
    public static func resolve() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "/run/current-system/sw/bin/claude",
        ]
        let fm = FileManager.default
        if let hit = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return hit
        }
        for dir in (Shell.loginShellPATH() ?? "").split(separator: ":") {
            let path = "\(dir)/claude"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}
