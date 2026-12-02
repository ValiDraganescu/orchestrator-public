import Foundation

/// A Grok Build "profile": its own `GROK_HOME`, therefore its own login
/// (`<home>/auth.json`), sessions, memory and config. The Grok twin of
/// `ClaudeProfile`; the master `~/.grok` is the default.
///
/// Dirs live at `~/.grok-profiles/<slug>/` — usable by hand
/// (`GROK_HOME=~/.grok-profiles/<slug> grok`). Grok still reads Claude
/// compatibility sources (`~/.claude/settings.json` hooks, `~/.claude/skills`)
/// from `$HOME` whatever `GROK_HOME` says; only the account and history
/// are separated.
public struct GrokProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let slug: String

    public init(id: UUID = UUID(), name: String, slug: String) {
        self.id = id
        self.name = name
        self.slug = slug
    }

    public var home: String { Self.directory(forSlug: slug) }

    public static var profilesRoot: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".grok-profiles")
    }

    public static func directory(forSlug slug: String) -> String {
        (profilesRoot as NSString).appendingPathComponent(slug)
    }

    public var shellAlias: String {
        "alias grok-\(slug)='GROK_HOME=~/.grok-profiles/\(slug) grok'"
    }

    public static func makeSlug(for name: String, taken: Set<String>) -> String {
        ClaudeProfile.makeSlug(for: name, taken: taken,
                               existsOnDisk: { FileManager.default.fileExists(atPath: directory(forSlug: $0)) })
    }
}

/// Which Grok account a project's Grok agents use. Persisted on
/// `PersistedRootV5.grokProfile`: nil = follow, "master", or a profile id.
public enum GrokProfileChoice: Equatable, Hashable, Sendable {
    /// The Grok profile named like the project's Claude profile, else `~/.grok`.
    case followClaude
    /// Always the master `~/.grok`.
    case master
    case profile(UUID)

    public init(persisted: String?) {
        switch persisted {
        case nil: self = .followClaude
        case "master"?: self = .master
        case let raw?: self = UUID(uuidString: raw).map(Self.profile) ?? .followClaude
        }
    }

    public var persisted: String? {
        switch self {
        case .followClaude: return nil
        case .master: return "master"
        case .profile(let id): return id.uuidString
        }
    }

    /// The profile this choice lands on (nil = master `~/.grok`).
    /// Following matches the Claude profile by slug, then by name.
    public func resolve(claudeProfile: ClaudeProfile?, grokProfiles: [GrokProfile]) -> GrokProfile? {
        switch self {
        case .master:
            return nil
        case .profile(let id):
            return grokProfiles.first { $0.id == id }
        case .followClaude:
            guard let claude = claudeProfile else { return nil }
            return grokProfiles.first { $0.slug == claude.slug }
                ?? grokProfiles.first { $0.name.caseInsensitiveCompare(claude.name) == .orderedSame }
        }
    }
}

/// Login state read straight from `<GROK_HOME>/auth.json` — Grok has no
/// `auth status` command, and the file carries the email and expiry.
public struct GrokAuthStatus: Equatable, Sendable {
    public var loggedIn: Bool
    public var email: String?
    public var expiresAt: String?

    public static let loggedOut = GrokAuthStatus(loggedIn: false)

    public init(loggedIn: Bool, email: String? = nil, expiresAt: String? = nil) {
        self.loggedIn = loggedIn
        self.email = email
        self.expiresAt = expiresAt
    }

    /// `auth.json` is `{ "<issuer>::<client>": { email, refresh_token, key, expires_at, … } }`.
    /// A refresh token means Grok can keep the session alive, so an
    /// expired access token still counts as logged in.
    public static func parse(_ data: Data) -> GrokAuthStatus {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .loggedOut }
        for case let entry as [String: Any] in obj.values {
            let refresh = (entry["refresh_token"] as? String) ?? ""
            let key = (entry["key"] as? String) ?? ""
            guard !refresh.isEmpty || !key.isEmpty else { continue }
            return GrokAuthStatus(loggedIn: true, email: entry["email"] as? String,
                                  expiresAt: entry["expires_at"] as? String)
        }
        return .loggedOut
    }

    public static func read(grokHome: String?) -> GrokAuthStatus {
        let path = (GrokHome.dir(grokHome: grokHome) as NSString).appendingPathComponent("auth.json")
        guard let data = FileManager.default.contents(atPath: path) else { return .loggedOut }
        return parse(data)
    }

    public var summary: String {
        guard loggedIn else { return "Not logged in" }
        return email ?? "Logged in"
    }
}
