import Foundation
import OrchestratorShared

/// The user's Grok profiles (see `GrokProfile`), persisted at
/// `<App Support>/grok-profiles.json`. Global like `ClaudeProfileStore`; a
/// project stores only its `GrokProfileChoice`.
@MainActor
public final class GrokProfileStore: ObservableObject {
    public static let shared = GrokProfileStore()

    @Published public private(set) var profiles: [GrokProfile] = []
    /// Login state per profile; `masterStatus` is `~/.grok`'s.
    @Published public private(set) var statuses: [UUID: GrokAuthStatus] = [:]
    @Published public private(set) var masterStatus: GrokAuthStatus = .loggedOut

    private let fileURL: URL
    private var loadFailed = false

    init(fileURL: URL = URL(fileURLWithPath: LogPath.dir()).deletingLastPathComponent()
            .appendingPathComponent("grok-profiles.json")) {
        self.fileURL = fileURL
        load()
        refreshStatuses()
    }

    // MARK: Lookup

    public func profile(_ id: UUID?) -> GrokProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    /// The profile a project's Grok agents run under (nil = `~/.grok`).
    public func resolvedProfile(choice: GrokProfileChoice, claudeProfileID: UUID?) -> GrokProfile? {
        choice.resolve(claudeProfile: ClaudeProfileStore.shared.profile(claudeProfileID), grokProfiles: profiles)
    }

    /// `GROK_HOME` for a project (nil = `~/.grok`, no env var).
    public func grokHome(choice: GrokProfileChoice, claudeProfileID: UUID?) -> String? {
        resolvedProfile(choice: choice, claudeProfileID: claudeProfileID)?.home
    }

    public func status(grokHome: String?) -> GrokAuthStatus {
        guard let grokHome else { return masterStatus }
        if let p = profiles.first(where: { $0.home == grokHome }) { return statuses[p.id] ?? .loggedOut }
        return GrokAuthStatus.read(grokHome: grokHome)
    }

    // MARK: Mutation

    @discardableResult
    public func create(name: String) throws -> GrokProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "Profile" : trimmed
        let profile = GrokProfile(name: display, slug: GrokProfile.makeSlug(for: display, taken: Set(profiles.map(\.slug))))
        try Self.provision(profile)
        profiles.append(profile)
        statuses[profile.id] = .loggedOut
        save()
        return profile
    }

    public func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = trimmed
        save()
    }

    /// Logs out, moves the dir to the Trash (it holds that account's
    /// sessions — recoverable, never `rm`'d) and forgets the profile.
    public func delete(_ id: UUID) async {
        guard let p = profile(id) else { return }
        await runGrok(["logout"], grokHome: p.home, tag: "\(p.slug)-logout")
        let url = URL(fileURLWithPath: p.home)
        if FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            catch { Log.info("GrokProfileStore: could not trash \(url.path): \(error)") }
        }
        profiles.removeAll { $0.id == id }
        statuses[id] = nil
        save()
    }

    public func logout(_ id: UUID?) async {
        let home = profile(id)?.home
        await runGrok(["logout"], grokHome: home, tag: "\(profile(id)?.slug ?? "master")-logout")
        refreshStatuses()
    }

    /// Re-reads every `auth.json` (cheap file reads, no subprocess).
    public func refreshStatuses() {
        masterStatus = GrokAuthStatus.read(grokHome: nil)
        var next: [UUID: GrokAuthStatus] = [:]
        for p in profiles { next[p.id] = GrokAuthStatus.read(grokHome: p.home) }
        statuses = next
    }

    func registerForTesting(_ profile: GrokProfile) { profiles.append(profile) }
    func unregisterForTesting(_ id: UUID) { profiles.removeAll { $0.id == id } }

    /// Seed-once: the dir (0700) plus the master's `config.toml` (UI and
    /// model preferences — never `auth.json`, sessions or memory).
    static func provision(_ profile: GrokProfile) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: profile.home, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let source = (GrokHome.master as NSString).appendingPathComponent("config.toml")
        let target = (profile.home as NSString).appendingPathComponent("config.toml")
        if !fm.fileExists(atPath: target), fm.fileExists(atPath: source) {
            try? fm.copyItem(atPath: source, toPath: target)
        }
    }

    /// Environment for a Grok process acting as a profile: login-shell
    /// PATH, `GROK_HOME`, no Orchestrator session identity.
    public static func environment(grokHome: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let path = Shell.loginShellPATH(), !path.isEmpty { env["PATH"] = path }
        for key in env.keys where key.hasPrefix("ORCHESTRATOR_") { env[key] = nil }
        env["GROK_HOME"] = grokHome
        return env
    }

    private func runGrok(_ args: [String], grokHome: String?, tag: String) async {
        guard let grok = GrokBinary.resolve() else { return }
        let logs = (LogPath.dir() as NSString).appendingPathComponent("grok-profiles")
        _ = try? await LoggedProcess.run(
            grok, args, environment: Self.environment(grokHome: grokHome),
            cwd: grokHome ?? GrokHome.master,
            log: (logs as NSString).appendingPathComponent("\(tag).log"),
            stdout: (logs as NSString).appendingPathComponent("\(tag).out"), timeout: 30)
    }

    // MARK: Persistence

    private struct Snapshot: Codable { var profiles: [GrokProfile] }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            profiles = try JSONDecoder().decode(Snapshot.self, from: data).profiles
        } catch {
            loadFailed = true
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("grok-profiles.json.undecodable-\(stamp).json")
            try? data.write(to: backup)
            Log.info("GrokProfileStore: grok-profiles.json failed to decode (\(error)) — copied to \(backup.lastPathComponent); saves disabled")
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
