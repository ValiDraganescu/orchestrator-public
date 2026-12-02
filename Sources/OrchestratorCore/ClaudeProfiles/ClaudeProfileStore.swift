import Foundation
import OrchestratorShared

/// Account state of one profile, from `claude auth status --json`.
public struct ClaudeProfileStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case checking
        case loggedOut
        case loggedIn
        case failed(String)
    }
    public var state: State
    public var email: String?
    public var orgName: String?
    public var subscriptionType: String?

    public static let checking = ClaudeProfileStatus(state: .checking)

    public init(state: State, email: String? = nil, orgName: String? = nil, subscriptionType: String? = nil) {
        self.state = state
        self.email = email
        self.orgName = orgName
        self.subscriptionType = subscriptionType
    }

    /// Parses `claude auth status --json`.
    public static func parse(_ data: Data) -> ClaudeProfileStatus? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = obj["loggedIn"] as? Bool else { return nil }
        guard loggedIn else { return ClaudeProfileStatus(state: .loggedOut) }
        return ClaudeProfileStatus(
            state: .loggedIn,
            email: obj["email"] as? String,
            orgName: obj["orgName"] as? String,
            subscriptionType: obj["subscriptionType"] as? String
        )
    }

    /// "jane@x.com · Acme · max", or the state when not logged in.
    public var summary: String {
        switch state {
        case .checking: return "Checking…"
        case .loggedOut: return "Not logged in"
        case .failed(let why): return why
        case .loggedIn:
            return [email, orgName, subscriptionType]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: " · ")
        }
    }
}

/// The user's Claude profiles (see `ClaudeProfile`), persisted at
/// `<App Support>/claude-profiles.json`. Global — not per project and not in
/// `state.json`; a project only stores the profile's id
/// (`RootProject.claudeProfileID`).
@MainActor
public final class ClaudeProfileStore: ObservableObject {
    public static let shared = ClaudeProfileStore()

    @Published public private(set) var profiles: [ClaudeProfile] = []
    @Published public private(set) var statuses: [UUID: ClaudeProfileStatus] = [:]

    private let fileURL: URL
    /// Set when the file existed but could not be decoded: saves are then
    /// refused so a schema slip can never wipe the list (the dirs and their
    /// logins would survive, but the app would forget them).
    private var loadFailed = false

    init(fileURL: URL = URL(fileURLWithPath: LogPath.dir()).deletingLastPathComponent()
            .appendingPathComponent("claude-profiles.json")) {
        self.fileURL = fileURL
        load()
    }

    // MARK: Lookup

    public func profile(_ id: UUID?) -> ClaudeProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    /// `CLAUDE_CONFIG_DIR` for a project's assignment; nil = master
    /// `~/.claude`. An id with no profile (deleted in another app instance,
    /// hand-edited state.json) also falls back to the master dir.
    public func configDir(for id: UUID?) -> String? {
        guard let id else { return nil }
        guard let p = profile(id) else {
            Log.info("ClaudeProfileStore: unknown profile \(id) — using ~/.claude")
            return nil
        }
        return p.configDir
    }

    // MARK: Mutation

    @discardableResult
    public func create(name: String) throws -> ClaudeProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "Profile" : trimmed
        let slug = ClaudeProfile.makeSlug(for: display, taken: Set(profiles.map(\.slug)))
        let profile = ClaudeProfile(name: display, slug: slug)
        try ClaudeProfileProvisioner.provision(profile)
        profiles.append(profile)
        statuses[profile.id] = ClaudeProfileStatus(state: .loggedOut)
        save()
        return profile
    }

    public func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = trimmed
        save()
    }

    /// Logs the profile out (drops its Keychain item), moves its dir to the
    /// Trash (it holds that account's transcripts and memory — recoverable,
    /// never `rm`'d) and forgets it. Callers reassign projects first.
    public func delete(_ id: UUID) async {
        guard let p = profile(id) else { return }
        _ = await runClaude(["auth", "logout"], profile: p, tag: "logout")
        let url = URL(fileURLWithPath: p.configDir)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                Log.info("ClaudeProfileStore: could not trash \(url.path): \(error)")
            }
        }
        profiles.removeAll { $0.id == id }
        statuses[id] = nil
        save()
    }

    /// Test seam: make `profile` resolvable without provisioning its dir or
    /// writing `claude-profiles.json`.
    func registerForTesting(_ profile: ClaudeProfile) { profiles.append(profile) }
    func unregisterForTesting(_ id: UUID) { profiles.removeAll { $0.id == id } }

    // MARK: Account

    public func refreshStatuses() {
        for p in profiles { Task { await refreshStatus(p.id) } }
    }

    public func refreshStatus(_ id: UUID) async {
        guard let p = profile(id) else { return }
        // Re-provision is seed-once and cheap; it recreates a dir the user
        // deleted by hand so the status call has somewhere to look.
        try? ClaudeProfileProvisioner.provision(p)
        if statuses[id] == nil { statuses[id] = .checking }
        let result = await runClaude(["auth", "status", "--json"], profile: p, tag: "status")
        let status: ClaudeProfileStatus
        switch result {
        case .success(let out):
            status = ClaudeProfileStatus.parse(out) ?? ClaudeProfileStatus(state: .failed("Unreadable auth status"))
        case .failure(let why):
            status = ClaudeProfileStatus(state: .failed(why))
        }
        statuses[id] = status
    }

    public func logout(_ id: UUID) async {
        guard let p = profile(id) else { return }
        _ = await runClaude(["auth", "logout"], profile: p, tag: "logout")
        await refreshStatus(id)
    }

    /// Environment for any process acting as `profile`: the login-shell
    /// PATH, `CLAUDE_CONFIG_DIR`, and no Orchestrator session identity (a
    /// profile command is not a team member).
    public static func environment(for profile: ClaudeProfile) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let path = Shell.loginShellPATH(), !path.isEmpty { env["PATH"] = path }
        for key in env.keys where key.hasPrefix("ORCHESTRATOR_") { env[key] = nil }
        env["CLAUDECODE"] = nil
        env["CLAUDE_CONFIG_DIR"] = profile.configDir
        return env
    }

    private enum RunResult { case success(Data), failure(String) }

    private func runClaude(_ args: [String], profile: ClaudeProfile, tag: String) async -> RunResult {
        guard let claude = ClaudeBinary.resolve() else { return .failure("claude CLI not found") }
        let logs = (LogPath.dir() as NSString).appendingPathComponent("claude-profiles")
        let log = (logs as NSString).appendingPathComponent("\(profile.slug)-\(tag).log")
        let out = (logs as NSString).appendingPathComponent("\(profile.slug)-\(tag).out")
        do {
            let outcome = try await LoggedProcess.run(
                claude, args, environment: Self.environment(for: profile),
                cwd: profile.configDir, log: log, stdout: out, timeout: 30)
            let data = FileManager.default.contents(atPath: out) ?? Data()
            if outcome.timedOut { return .failure("claude \(args.joined(separator: " ")) timed out") }
            // `auth status` exits non-zero when logged out but still prints JSON.
            if outcome.status != 0, ClaudeProfileStatus.parse(data) == nil {
                return .failure(outcome.logTail.split(separator: "\n").last.map(String.init) ?? "exit \(outcome.status)")
            }
            return .success(data)
        } catch {
            return .failure("\(error)")
        }
    }

    // MARK: Persistence

    private struct Snapshot: Codable { var profiles: [ClaudeProfile] }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            profiles = try JSONDecoder().decode(Snapshot.self, from: data).profiles
        } catch {
            loadFailed = true
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("claude-profiles.json.undecodable-\(stamp).json")
            try? data.write(to: backup)
            Log.info("ClaudeProfileStore: claude-profiles.json failed to decode (\(error)) — copied to \(backup.lastPathComponent); saves disabled")
        }
    }

    private func save() {
        guard !loadFailed else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Snapshot(profiles: profiles)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
