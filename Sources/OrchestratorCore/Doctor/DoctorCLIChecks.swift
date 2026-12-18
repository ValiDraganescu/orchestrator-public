import Foundation
import OrchestratorShared

/// Command-line tools: present on this machine, which version, logged in
/// where it matters. Binaries resolve the way the app resolves them
/// (well-known paths, then the login-shell PATH), never through a shell.
public enum DoctorCLIChecks {
    public static var checks: [DoctorCheck] { [git, gh, claude, grok, node, helpers] }

    static let git = DoctorCheck(id: "cli.git", group: .cli, name: "git", neededBy: ["worktrees", "pull-requests"]) { c in
        guard let bin = DoctorProbe.resolve("git", preferring: ["/usr/bin/git"]) else {
            return c.missing("not found", impact: "worktrees, the treemap and the release flow cannot run git",
                             fix: "xcode-select --install")
        }
        let out = await DoctorProbe.run(bin, ["--version"], tag: "git-version")
        let version = DoctorParsers.version(in: out.firstLine) ?? "unknown version"
        return c.ok("\(version) · \(DoctorProbe.abbreviate(bin))")
    }

    static let gh = DoctorCheck(id: "cli.gh", group: .cli, name: "gh", neededBy: ["pull-requests"]) { c in
        guard let bin = DoctorProbe.resolve("gh") else {
            return c.missing("not found", impact: "GitHub pull requests cannot be listed or reviewed",
                             fix: "nix profile install nixpkgs#gh && gh auth login")
        }
        let versionOut = await DoctorProbe.run(bin, ["--version"], tag: "gh-version")
        let version = DoctorParsers.version(in: versionOut.firstLine) ?? "unknown version"
        let authOut = await DoctorProbe.run(bin, ["auth", "status"], tag: "gh-auth-status",
                                            environment: DoctorProbe.environment(extra: ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"]))
        let where_ = DoctorProbe.abbreviate(bin)
        if authOut.timedOut {
            return c.attention("\(version) · \(where_) · auth status timed out",
                               impact: "pull request reviews may fail to authenticate", fix: "gh auth status")
        }
        let auth = DoctorParsers.ghAuthStatus(authOut.text)
        guard auth.loggedIn, let account = auth.account else {
            return c.attention("\(version) · \(where_) · not logged in",
                               impact: "GitHub pull requests cannot be listed or reviewed", fix: "gh auth login")
        }
        var parts = ["\(version)", where_, "logged in as \(account)"]
        if !auth.scopes.isEmpty { parts.append("scopes " + auth.scopes.joined(separator: ", ")) }
        if let proto = auth.gitProtocol { parts.append(proto) }
        let detail = parts.joined(separator: " · ")
        if !auth.scopes.isEmpty && !auth.scopes.contains("repo") {
            return c.attention(detail, impact: "the token lacks the repo scope, private pull requests are invisible",
                               fix: "gh auth refresh -s repo")
        }
        return c.ok(detail)
    }

    static let claude = DoctorCheck(id: "cli.claude", group: .cli, name: "claude", neededBy: ["agents"]) { c in
        guard let bin = ClaudeBinary.resolve() else {
            return c.missing("not found", impact: "no agent terminal can boot, worktree icons stop",
                             fix: "curl -fsSL https://claude.ai/install.sh | bash")
        }
        let versionOut = await DoctorProbe.run(bin, ["--version"], tag: "claude-version")
        let version = DoctorParsers.version(in: versionOut.firstLine) ?? "unknown version"
        let where_ = DoctorProbe.abbreviate(bin)
        let authOut = await DoctorProbe.run(bin, ["auth", "status", "--json"], tag: "claude-auth-status")
        if authOut.timedOut || authOut.launchError != nil {
            return c.attention("\(version) · \(where_) · login state unknown (auth status did not answer)",
                               impact: "an agent terminal may land on the login screen", fix: "claude auth status")
        }
        // `auth status` exits non-zero when logged out but still prints JSON.
        let json = authOut.text.data(using: .utf8).flatMap { data -> Data? in
            guard let start = authOut.text.firstIndex(of: "{") else { return nil }
            return String(authOut.text[start...]).data(using: .utf8) ?? data
        }
        guard let json, let status = ClaudeProfileStatus.parse(json) else {
            return c.attention("\(version) · \(where_) · login state unreadable",
                               impact: "an agent terminal may land on the login screen", fix: "claude auth status")
        }
        switch status.state {
        case .loggedIn:
            return c.ok("\(version) · \(where_) · logged in" + (status.summary.isEmpty ? "" : " as \(status.summary)"))
        case .loggedOut:
            return c.attention("\(version) · \(where_) · not logged in",
                               impact: "every new agent terminal stops at the login screen", fix: "claude auth login")
        case .checking, .failed:
            return c.attention("\(version) · \(where_) · \(status.summary)",
                               impact: "an agent terminal may land on the login screen", fix: "claude auth status")
        }
    }

    static let grok = DoctorCheck(id: "cli.grok", group: .cli, name: "grok") { c in
        guard let bin = GrokBinary.resolve() else {
            return c.off("not installed · optional: Grok Build terminals, ask_grok, grok_image and grok_video need it",
                         fix: "https://docs.x.ai/docs/grok-build")
        }
        let where_ = DoctorProbe.abbreviate(bin)
        let auth = GrokAuthStatus.read(grokHome: nil)
        let versionOut = await DoctorProbe.run(bin, ["--version"], tag: "grok-version", timeout: 5)
        let version = versionOut.timedOut ? nil : DoctorParsers.version(in: versionOut.firstLine)
        let head = [version, where_].compactMap { $0 }.joined(separator: " · ")
        guard auth.loggedIn else {
            return c.attention("\(head) · not logged in",
                               impact: "Grok Build terminals, ask_grok, grok_image and grok_video fail until you log in", fix: "grok login")
        }
        return c.ok("\(head) · logged in" + (auth.email.map { " as \($0)" } ?? ""))
    }

    static let node = DoctorCheck(id: "cli.node", group: .cli, name: "node · package manager", neededBy: ["worktrees"]) { c in
        let home = DoctorProbe.home
        // nvm puts the default version's bin dir on the login-shell PATH; a
        // machine without a login shell PATH still has `~/.nvm/alias/default`.
        var nodeBin = DoctorProbe.resolveOnLoginPATH("node")
        var viaNvm = nodeBin?.contains("/.nvm/") ?? false
        if nodeBin == nil,
           let alias = FileManager.default.contents(atPath: "\(home)/.nvm/alias/default").map({ String(decoding: $0, as: UTF8.self) }),
           let v = DoctorParsers.nvmDefaultVersion(alias) {
            let candidate = "\(home)/.nvm/versions/node/v\(v)/bin/node"
            if FileManager.default.isExecutableFile(atPath: candidate) { nodeBin = candidate; viaNvm = true }
        }
        if nodeBin == nil { nodeBin = DoctorProbe.resolve("node") }
        guard let nodeBin else {
            return c.missing("node not found", impact: "worktree auto-install and the browser extension build cannot run",
                             fix: "nix profile install nixpkgs#nodejs")
        }
        let nodeOut = await DoctorProbe.run(nodeBin, ["--version"], tag: "node-version")
        let nodeVersion = DoctorParsers.version(in: nodeOut.firstLine) ?? "?"
        var parts = ["node \(nodeVersion)" + (viaNvm ? " via nvm" : "")]
        // The package manager next to node first (nvm installs pnpm per
        // version), then anywhere on the PATH.
        let binDir = (nodeBin as NSString).deletingLastPathComponent
        var manager: (name: String, path: String)?
        for name in ["pnpm", "yarn", "bun", "npm"] {
            if let p = DoctorProbe.resolve(name, preferring: ["\(binDir)/\(name)"]) { manager = (name, p); break }
        }
        guard let manager else {
            return c.attention(parts.joined(separator: " · ") + " · no package manager",
                               impact: "worktree auto-install cannot install dependencies",
                               fix: "corepack enable pnpm")
        }
        let pmOut = await DoctorProbe.run(manager.path, ["--version"], tag: "\(manager.name)-version")
        parts.append("\(manager.name) \(DoctorParsers.version(in: pmOut.firstLine) ?? "?")")
        parts.append("used by worktree auto-install")
        return c.ok(parts.joined(separator: " · "))
    }

    /// The app's own ffmpeg, ffprobe and uv (`BundledHelpers`,
    /// `Contents/Helpers/bin`): watch_video, YouTube downloads and the video
    /// agent's tools. Missing only in a build without them (`swift run`, or
    /// a bundle made without `scripts/build-helpers.sh`).
    static let helpers = DoctorCheck(id: "cli.helpers", group: .cli, name: "ffmpeg · ffprobe · uv (in the app)", neededBy: ["video", "audio", "watch-video"]) { c in
        let names = ["ffmpeg", "ffprobe", "uv"]
        let absent = names.filter { BundledHelpers.path($0) == nil }
        guard absent.isEmpty, let ffmpeg = BundledHelpers.path("ffmpeg"), let uv = BundledHelpers.path("uv") else {
            return c.missing("\(absent.joined(separator: ", ")) not in this build",
                             impact: "watch_video, YouTube downloads and the Video tab's tools look for their own on the login PATH, or build ffmpeg with nix",
                             fix: "build the app with `make app` (scripts/build-helpers.sh makes them)")
        }
        let ff = await DoctorProbe.run(ffmpeg, ["-hide_banner", "-version"], tag: "ffmpeg-version")
        let uvOut = await DoctorProbe.run(uv, ["--version"], tag: "uv-version")
        let ffVersion = DoctorParsers.version(in: ff.firstLine) ?? "?"
        let uvVersion = DoctorParsers.version(in: uvOut.firstLine) ?? "?"
        return c.ok("ffmpeg \(ffVersion) · uv \(uvVersion) · \(DoctorProbe.abbreviate(BundledHelpers.directory ?? ""))")
    }
}
