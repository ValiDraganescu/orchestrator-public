import Foundation
import OrchestratorCore
import OrchestratorShared

/// Runs `git` for the docs checkout. Every call goes through `LoggedProcess`
/// (log file, `terminationHandler`, timeout), so nothing here blocks a thread
/// or needs the main actor. stdout is captured to a file and read back.
public struct DocsGit: Sendable {
    public struct Output: Sendable {
        public var status: Int32
        public var timedOut: Bool
        public var stdout: String
        /// What git wrote to stderr (the log's tail, without the command line).
        public var detail: String

        public var ok: Bool { status == 0 && !timedOut }
        public var trimmed: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        /// stdout of a `-z` command, split on NUL.
        public var nulSeparated: [String] { stdout.split(separator: "\0").map(String.init) }
    }

    /// Where logs and captured stdout go.
    public var logDirectory: String
    /// The git binary; nil probes the well-known paths, then `PATH`.
    public var gitPath: String?

    public init(logDirectory: String? = nil, gitPath: String? = nil) {
        self.logDirectory = logDirectory ?? DocsGit.defaultLogDirectory()
        self.gitPath = gitPath
    }

    /// `<App Support>/<namespace>/project-docs/logs`.
    public static func defaultLogDirectory() -> String {
        DocsSettings.defaultDirectory().appendingPathComponent("logs", isDirectory: true).path
    }

    /// The git binary, found without a subprocess: the paths
    /// `Worktrees.resolveGitURL()` probes, the Nix profiles, then `PATH`.
    public static func locateGit(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git", "/opt/local/bin/git",
            "/run/current-system/sw/bin/git", "\(home)/.nix-profile/bin/git",
            "/etc/profiles/per-user/\(NSUserName())/bin/git", "/nix/var/nix/profiles/default/bin/git",
        ] + (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/git" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs `git <args>` in `cwd`. Never throws: a git that can't be found or
    /// started comes back as a failed `Output` with the reason in `detail`.
    /// `probe` marks a question whose "no" is a non-zero exit (does this ref
    /// exist?): its log is never kept.
    public func run(_ args: [String], in cwd: URL, timeout: TimeInterval = 60, probe: Bool = false) async -> Output {
        guard let git = gitPath ?? DocsGit.locateGit() else {
            return Output(status: 127, timedOut: false, stdout: "", detail: "git not found")
        }
        var env = ProcessInfo.processInfo.environment
        // A caller's own git context (a hook, a test run from one) must not
        // redirect our commands to another repository.
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX", "GIT_COMMON_DIR"] { env[key] = nil }
        env["LC_ALL"] = "C"   // error text we match on stays English
        env["GIT_TERMINAL_PROMPT"] = "0"

        let name = "git-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
        let log = (logDirectory as NSString).appendingPathComponent("\(name).log")
        let out = (logDirectory as NSString).appendingPathComponent("\(name).out")
        defer { try? FileManager.default.removeItem(atPath: out) }
        do {
            let outcome = try await LoggedProcess.run(git, args, environment: env, cwd: cwd.path,
                                                      log: log, stdout: out, timeout: timeout)
            let stdout = String(decoding: FileManager.default.contents(atPath: out) ?? Data(), as: UTF8.self)
            let detail = outcome.logTail.split(separator: "\n").filter { !$0.hasPrefix("$ ") }.joined(separator: "\n")
            let output = Output(status: outcome.status, timedOut: outcome.timedOut, stdout: stdout,
                                detail: outcome.timedOut ? "timed out after \(Int(timeout))s\n\(detail)" : detail)
            // A failure's log stays for the operator; a success's goes.
            if output.ok || probe { try? FileManager.default.removeItem(atPath: log) }
            return output
        } catch {
            return Output(status: -1, timedOut: false, stdout: "", detail: "\(error)")
        }
    }
}
