import Darwin
import Foundation
import OrchestratorShared

public enum Shell {
    public static func loginShellPath() -> String {
        if let pw = getpwuid(getuid()), let cString = pw.pointee.pw_shell {
            let path = String(cString: cString)
            if !path.isEmpty { return path }
        }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"], !envShell.isEmpty {
            return envShell
        }
        return "/bin/zsh"
    }

    public static func loginArgv0(for shellPath: String) -> String {
        "-" + (shellPath as NSString).lastPathComponent
    }

    /// Build the env block for a spawned shell. Per PRD FR-5, every call
    /// site has a project's socket path in hand — no fallback to a global
    /// default. `projectSocketPath` is injected as `ORCHESTRATOR_SOCKET`
    /// so `orc` (CLI + MCP stdio server) in the spawned shell reaches
    /// exactly the listener that owns the session's project.
    public static func defaultEnvironment(projectSocketPath: String, sessionID: UUID? = nil, parentSessionID: UUID? = nil, claudeConfigDir: String? = nil) -> [String] {
        var env = ProcessInfo.processInfo.environment
        // The project's Claude profile: a `claude` typed by hand into any of
        // the project's shells runs on the same account as the Claudes we
        // launch. nil = the master `~/.claude`, so drop any value the app
        // itself inherited (launched from a terminal that exported one).
        env["CLAUDE_CONFIG_DIR"] = claudeConfigDir
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }

        env["ORCHESTRATOR_SOCKET"] = projectSocketPath
        if let sessionID { env["ORCHESTRATOR_SESSION_ID"] = sessionID.uuidString }
        if let parentSessionID { env["ORCHESTRATOR_PARENT_SESSION_ID"] = parentSessionID.uuidString }

        // When Orchestrator is launched from the Dock/Finder, launchd hands the
        // app process a minimal PATH (/usr/bin:/bin:/usr/sbin:/sbin + /etc/paths.d)
        // — the nvm/nix/pyenv/pnpm entries that ~/.zshrc adds are absent because
        // launchd never sources the user's shell rc files. The PTY login shell we
        // spawn DOES re-source ~/.zshrc, so commands typed directly into it resolve
        // fine; but a non-login subshell launched from it (e.g. `bash scripts/dev.sh`)
        // inherits only the process PATH and so loses `node`, `aws`, etc. Launching
        // Orchestrator from a terminal masks the bug because the app then inherits
        // that terminal's already-built PATH. Reconstruct the real login-shell PATH
        // here so every spawned shell — and every subshell it forks — starts with it,
        // independent of how the app was launched. Harmless on terminal launches
        // (the interactive zsh re-applies ~/.zshrc on top either way).
        if let loginPath = loginShellPATH(), !loginPath.isEmpty {
            env["PATH"] = loginPath
        }
        if let orcPath = orcBinaryPath() {
            env["ORCHESTRATOR_BIN"] = orcPath
            let orcDir = (orcPath as NSString).deletingLastPathComponent
            let existingPath = env["PATH"] ?? ""
            env["PATH"] = existingPath.isEmpty ? orcDir : "\(orcDir):\(existingPath)"
        }
        // The app's ffmpeg, ffprobe and uv last: they fill a gap (the video
        // agent's tools run with `uv run --script`) and never shadow the
        // user's own versions (docs/architecture/bundled-tooling.md).
        if let helpers = BundledHelpers.directory {
            let parts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
            if !parts.contains(helpers) { env["PATH"] = (parts + [helpers]).joined(separator: ":") }
        }

        return env.map { "\($0.key)=\($0.value)" }
    }

    // Resolve the PATH an interactive login shell would have (nvm/nix/pyenv/pnpm
    // additions from ~/.zshrc etc.) by asking the login shell directly. Cached for
    // the process lifetime — spawning a shell per terminal would be wasteful, and
    // the value can't change without the user editing their rc files and restarting.
    //
    // NOT a `static let` lazy: Swift lazies are `dispatch_once`, and spawning a
    // `Process` from inside a once initializer can re-enter via the AppKit view
    // graph and SIGTRAP with a recursive-lock crash (we hit exactly this with
    // `Worktrees.gitURL`). `NSLock`-guarded `nonisolated(unsafe)` storage instead,
    // matching `Worktrees.resolveGitURL()`.
    nonisolated(unsafe) private static var cachedLoginShellPATH: String?
    nonisolated(unsafe) private static var loginShellPATHResolved = false
    private static let loginShellPATHLock = NSLock()

    public static func loginShellPATH() -> String? {
        loginShellPATHLock.lock()
        defer { loginShellPATHLock.unlock() }
        if loginShellPATHResolved { return cachedLoginShellPATH }
        loginShellPATHResolved = true
        cachedLoginShellPATH = resolveLoginShellPATH()
        return cachedLoginShellPATH
    }

    private static func resolveLoginShellPATH() -> String? {
        let shell = loginShellPath()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: shell)
        // -l: login shell sources the user's rc files; -i: interactive so ~/.zshrc
        // runs (many setups gate PATH additions on interactive). `-c 'printf %s $PATH'`
        // emits the resulting PATH with no trailing newline.
        proc.arguments = ["-lic", "printf %s \"$PATH\""]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let path = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : path
        } catch {
            return nil
        }
    }

    /// Path to the bundled `orc` next to our executable, when it exists.
    public static func orcBinaryPath() -> String? {
        guard let exec = Bundle.main.executablePath else { return nil }
        let dir = (exec as NSString).deletingLastPathComponent
        let candidate = (dir as NSString).appendingPathComponent("orc")
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }
}
