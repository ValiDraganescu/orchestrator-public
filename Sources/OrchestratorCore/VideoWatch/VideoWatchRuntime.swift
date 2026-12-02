import Foundation

/// The private toolchain `watch_video` runs on, provisioned on first use under
/// `<video-watch>/runtime/` and never on the user's PATH:
///
/// - **ffmpeg / ffprobe** — `nix build nixpkgs#ffmpeg-headless.bin` into an
///   out-link (a GC root, so nix never collects it). Falls back to an ffmpeg
///   already on the login PATH when nix is absent.
/// - **crv** ([claude-real-video](https://github.com/HUANGCHIHHUNGLeo/claude-real-video),
///   pinned) — a uv-managed venv with the base package only (Pillow +
///   yt-dlp with its bundled deno). No Whisper extra: speech is transcribed
///   in-app by Parakeet (`VideoWatchTranscriber`) and handed to crv as a
///   subtitle sidecar, so crv never transcribes.
public struct VideoWatchRuntime: Sendable {
    public static let crvVersion = "0.10.7"
    public static let pythonVersion = "3.12"

    public struct Resolved: Sendable {
        public var crv: String
        public var ytDlp: String
        public var ffmpeg: String
        public var ffprobe: String
        public var binDirectories: [String]
    }

    public let root: String

    public init(root: String) { self.root = root }

    var venv: String { (root as NSString).appendingPathComponent("venv") }
    var crvPath: String { (venv as NSString).appendingPathComponent("bin/crv") }
    var marker: String { (venv as NSString).appendingPathComponent(".orchestrator-requirement") }
    var ffmpegLink: String { (root as NSString).appendingPathComponent("ffmpeg") }
    /// nix suffixes a non-default output's out-link with its name.
    var ffmpegBin: String { (root as NSString).appendingPathComponent("ffmpeg-bin/bin") }
    var uvLink: String { (root as NSString).appendingPathComponent("uv") }
    var log: String { (root as NSString).appendingPathComponent("provision.log") }

    static var requirement: String { "claude-real-video==\(crvVersion)" }

    /// Everything installed and current → no work, no subprocess.
    public var isProvisioned: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: crvPath)
            && (try? String(contentsOfFile: marker, encoding: .utf8)) == Self.requirement
            && ffmpegDirectory() != nil
    }

    /// Installs what is missing. Long on the first call (~1 min crv, ~20s
    /// ffmpeg), instant after.
    public func ensure() async throws -> Resolved {
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let env = Self.environment(extraPath: [])

        if ffmpegDirectory() == nil {
            guard let nix = Self.firstExecutable(Self.nixCandidates) else {
                throw VideoWatchError.runtime(
                    "ffmpeg is missing and nix is not installed to provision it. Install ffmpeg (e.g. `nix profile install nixpkgs#ffmpeg-headless`) and retry.")
            }
            try await step(nix, ["--extra-experimental-features", "nix-command flakes",
                                 "build", "nixpkgs#ffmpeg-headless.bin", "--out-link", ffmpegLink],
                          env: env, what: "provisioning ffmpeg through nix")
            guard ffmpegDirectory() != nil else {
                throw VideoWatchError.runtime("nix built ffmpeg but \(ffmpegBin)/ffmpeg is missing — see \(log)")
            }
        }

        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: crvPath)
            || (try? String(contentsOfFile: marker, encoding: .utf8)) != Self.requirement {
            let uv = try await resolveUV(env: env)
            // A fresh venv on every pin change: `pip install` never removes
            // what an earlier requirement pulled in (the old Whisper extras
            // left 1.3 GB of torch behind).
            try? fm.removeItem(atPath: venv)
            try await step(uv, ["venv", "--python", Self.pythonVersion, venv],
                           env: env, what: "creating the crv Python environment")
            try await step(uv, ["pip", "install", "--python", (venv as NSString).appendingPathComponent("bin/python"),
                                Self.requirement],
                           env: env, what: "installing \(Self.requirement)")
            guard fm.isExecutableFile(atPath: crvPath) else {
                throw VideoWatchError.runtime("crv install finished but \(crvPath) is missing — see \(log)")
            }
            try Self.requirement.write(toFile: marker, atomically: true, encoding: .utf8)
        }

        guard let ffmpeg = ffmpegDirectory() else {
            throw VideoWatchError.runtime("ffmpeg vanished during provisioning")
        }
        let venvBin = (venv as NSString).appendingPathComponent("bin")
        return Resolved(crv: crvPath,
                        ytDlp: (venvBin as NSString).appendingPathComponent("yt-dlp"),
                        ffmpeg: (ffmpeg as NSString).appendingPathComponent("ffmpeg"),
                        ffprobe: (ffmpeg as NSString).appendingPathComponent("ffprobe"),
                        binDirectories: [ffmpeg, venvBin])
    }

    /// Our nix out-link first, then any ffmpeg the user already has.
    func ffmpegDirectory() -> String? {
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: (ffmpegBin as NSString).appendingPathComponent("ffmpeg")),
           fm.isExecutableFile(atPath: (ffmpegBin as NSString).appendingPathComponent("ffprobe")) {
            return ffmpegBin
        }
        for dir in Self.searchPath() {
            if fm.isExecutableFile(atPath: (dir as NSString).appendingPathComponent("ffmpeg")),
               fm.isExecutableFile(atPath: (dir as NSString).appendingPathComponent("ffprobe")) {
                return dir
            }
        }
        return nil
    }

    private func resolveUV(env: [String: String]) async throws -> String {
        let linked = (uvLink as NSString).appendingPathComponent("bin/uv")
        let found = Self.firstExecutable(Self.uvCandidates + [linked]
            + Self.searchPath().map { ($0 as NSString).appendingPathComponent("uv") })
        if let found { return found }
        guard let nix = Self.firstExecutable(Self.nixCandidates) else {
            throw VideoWatchError.runtime(
                "uv is not installed and nix is not available to provision it. Install uv (https://docs.astral.sh/uv/) and retry.")
        }
        try await step(nix, ["--extra-experimental-features", "nix-command flakes",
                             "build", "nixpkgs#uv", "--out-link", uvLink],
                       env: env, what: "provisioning uv through nix")
        guard FileManager.default.isExecutableFile(atPath: linked) else {
            throw VideoWatchError.runtime("nix built uv but \(linked) is missing — see \(log)")
        }
        return linked
    }

    private func step(_ exe: String, _ args: [String], env: [String: String], what: String) async throws {
        Log.info("video-watch: \(what)")
        let outcome = try await LoggedProcess.run(exe, args, environment: env, log: log,
                                                      append: true, timeout: 20 * 60)
        guard outcome.status == 0, !outcome.timedOut else {
            throw VideoWatchError.runtime(
                "\(what) failed (\(outcome.timedOut ? "timed out" : "exit \(outcome.status)")):\n\(outcome.logTail)")
        }
    }

    // MARK: - Environment

    static let nixCandidates = [
        "/nix/var/nix/profiles/default/bin/nix",
        "/run/current-system/sw/bin/nix",
        NSHomeDirectory() + "/.nix-profile/bin/nix",
    ]

    static let uvCandidates = [
        NSHomeDirectory() + "/.local/bin/uv",
        NSHomeDirectory() + "/.nix-profile/bin/uv",
        "/run/current-system/sw/bin/uv",
        "/opt/homebrew/bin/uv",
        "/usr/local/bin/uv",
        NSHomeDirectory() + "/.cargo/bin/uv",
    ]

    static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The login shell's PATH (the app itself launches with launchd's bare
    /// one) plus the system dirs.
    static func searchPath() -> [String] {
        let login = (Shell.loginShellPATH() ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (login + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).filter { seen.insert($0).inserted }
    }

    /// Env for provisioning steps and crv runs. nix needs a CA bundle it only
    /// finds through the shell profile, which launchd never sources.
    static func environment(extraPath: [String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (extraPath + searchPath()).joined(separator: ":")
        if env["NIX_SSL_CERT_FILE"] == nil {
            let bundle = "/nix/var/nix/profiles/default/etc/ssl/certs/ca-bundle.crt"
            if FileManager.default.fileExists(atPath: bundle) { env["NIX_SSL_CERT_FILE"] = bundle }
        }
        env["PYTHONUNBUFFERED"] = "1"
        // crv's own library index (~/.crv/memory.db) is off: analyses live in
        // Orchestrator's cache and are found by analysis id.
        env["CRV_NO_MEMORY"] = "1"
        return env
    }
}
