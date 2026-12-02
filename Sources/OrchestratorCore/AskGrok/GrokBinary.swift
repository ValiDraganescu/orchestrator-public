import Foundation

/// Where xAI's `grok` CLI (Grok Build) lives, for `ask_grok`. The app is
/// launched with launchd's bare PATH, so this probes the installer's
/// locations first (subprocess-free), then the login-shell PATH — same
/// philosophy as `ClaudeBinary`.
public enum GrokBinary {
    public static func resolve() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.grok/bin/grok",
            "\(home)/.local/bin/grok",
            "/opt/homebrew/bin/grok",
            "/usr/local/bin/grok",
            "/run/current-system/sw/bin/grok",
        ]
        let fm = FileManager.default
        if let hit = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return hit
        }
        for dir in (Shell.loginShellPATH() ?? "").split(separator: ":") {
            let path = "\(dir)/grok"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}
