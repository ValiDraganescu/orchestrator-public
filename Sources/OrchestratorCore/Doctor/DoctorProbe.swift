import Foundation
import OrchestratorShared

/// The primitives every doctor check is built from: find a binary without a
/// shell, run it with a short timeout and capture its output, make one
/// HTTP request with a short timeout, size a directory. Nothing here
/// touches the main actor, and nothing spawns from a `static let`.
enum DoctorProbe {
    /// Default budget for a subprocess that does not talk to the network.
    static let localTimeout: TimeInterval = 8
    /// Budget for anything that goes over the network.
    static let networkTimeout: TimeInterval = 3

    static var home: String { NSHomeDirectory() }

    /// Where every tool on this machine tends to live, in probe order.
    /// Each entry is one `stat()`; the login-shell PATH comes after.
    static var wellKnownBinDirs: [String] {
        let user = NSUserName()
        return [
            "\(home)/.local/bin",
            "\(home)/bin",
            "\(home)/.nix-profile/bin",
            "/etc/profiles/per-user/\(user)/bin",
            "/run/current-system/sw/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/local/bin",
            "/usr/bin",
            "/bin",
        ]
    }

    /// Resolve `name` the way `ClaudeBinary` / `Worktrees.resolveGitURL`
    /// do: well-known paths first (no subprocess), then every directory
    /// of the login-shell PATH (one subprocess, cached process-wide).
    static func resolve(_ name: String, preferring extra: [String] = []) -> String? {
        let fm = FileManager.default
        for path in extra where fm.isExecutableFile(atPath: path) { return path }
        for dir in wellKnownBinDirs {
            let path = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return resolveOnLoginPATH(name)
    }

    /// Only the login-shell PATH, for tools that are version-managed
    /// (nvm's `node` lives under `~/.nvm/versions/node/<v>/bin`).
    static func resolveOnLoginPATH(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in (Shell.loginShellPATH() ?? "").split(separator: ":") {
            let path = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// `~/x/y` → `/Users/me/x/y`, for paths read from the user's config.
    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// `/Users/me/x/y` → `~/x/y`, for details shown to the user.
    static func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Subprocess

    struct Output: Sendable {
        var status: Int32
        /// stdout and stderr, interleaved as the tool wrote them.
        var text: String
        var timedOut: Bool
        var launchError: String?

        var succeeded: Bool { status == 0 && !timedOut && launchError == nil }
        var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var firstLine: String {
            trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
                .first.map(String.init) ?? ""
        }
    }

    /// The environment a check's subprocess gets: the user's login-shell
    /// PATH, no Orchestrator session identity, no nested-Claude marker.
    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let path = Shell.loginShellPATH(), !path.isEmpty { env["PATH"] = path }
        for key in env.keys where key.hasPrefix("ORCHESTRATOR_") { env[key] = nil }
        env["CLAUDECODE"] = nil
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// Run one tool to completion (or `timeout`) and hand back everything
    /// it printed. Output goes through a log file under the app's log
    /// directory (`doctor/<tag>.log`), never a pipe, so a chatty tool can
    /// never block on a full buffer.
    static func run(_ executable: String, _ arguments: [String], tag: String,
                    environment env: [String: String]? = nil,
                    timeout: TimeInterval = localTimeout) async -> Output {
        let dir = (LogPath.dir() as NSString).appendingPathComponent("doctor")
        let safeTag = tag.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" }
        let log = (dir as NSString).appendingPathComponent("\(String(safeTag)).log")
        do {
            let outcome = try await LoggedProcess.run(
                executable, arguments, environment: env ?? environment(),
                log: log, timeout: timeout)
            let raw = FileManager.default.contents(atPath: log).map { String(decoding: $0, as: UTF8.self) } ?? ""
            // The first line is the `$ cmd` banner `LoggedProcess` writes.
            let body = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                .dropFirst().first.map(String.init) ?? ""
            return Output(status: outcome.status, text: body, timedOut: outcome.timedOut)
        } catch {
            return Output(status: -1, text: "", timedOut: false, launchError: "\(error)")
        }
    }

    // MARK: HTTP

    struct HTTPResult: Sendable {
        var statusCode: Int?
        var latencyMs: Int
        var body: String
        var error: String?
    }

    /// One GET with `networkTimeout` on both the request and the whole
    /// transfer. Never throws: a failure is `error`.
    static func get(_ url: URL, headers: [String: String] = [:],
                    timeout: TimeInterval = networkTimeout) async -> HTTPResult {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let t0 = Date()
        do {
            let (data, response) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let code = (response as? HTTPURLResponse)?.statusCode
            let body = String(decoding: data.prefix(4096), as: UTF8.self)
            return HTTPResult(statusCode: code, latencyMs: ms, body: body)
        } catch {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return HTTPResult(statusCode: nil, latencyMs: ms, body: "", error: error.localizedDescription)
        }
    }

    // MARK: Filesystem

    static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Total size of every regular file under `path` (follows nothing).
    static func directorySize(_ path: String) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: URL(fileURLWithPath: path),
                                    includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                    options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB]
        return f.string(fromByteCount: bytes)
    }

    static func formatAgo(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86_400 { return "\(s / 3600) h" }
        return "\(s / 86_400) d"
    }
}
