import Foundation

/// Creates a profile dir so its first Claude boots straight into a session.
///
/// A fresh `CLAUDE_CONFIG_DIR` has no `.claude.json` (→ theme picker /
/// onboarding) and no `settings.json` (→ the `--dangerously-skip-permissions`
/// acceptance dialog). Orchestrator launches unattended Claudes (PR
/// reviewers, worktree agents) that would sit on those screens forever, so provisioning
/// copies ONLY the UI acknowledgements from the master config. Never the
/// account (`oauthAccount`, `userID`), never memory, MCP servers, projects or
/// any other setting — profiles are isolated by design. Seed-once: an
/// existing file is never rewritten — only `sharedSettingsKeys` the profile
/// lacks are merged into it.
public enum ClaudeProfileProvisioner {
    /// `.claude.json` keys that only record "the user has seen this screen".
    static let onboardingKeys = [
        "hasCompletedOnboarding",
        "lastOnboardingVersion",
        "lastReleaseNotesSeen",
        "hasCompletedClaudeInChromeOnboarding",
        "hasIdeOnboardingBeenShown",
        "hasIdeAutoConnectDialogBeenShown",
        "effortCalloutDismissed",
        "effortCalloutV2Dismissed",
        "installMethod",
        "autoUpdates",
        "autoUpdatesProtectedForNative",
    ]

    /// `settings.json` keys that suppress a blocking startup prompt.
    static let settingsKeys = [
        "skipDangerousModePermissionPrompt",
        "theme",
    ]

    /// Cosmetic `settings.json` keys the profile shares with the master
    /// config: the custom bottom bar. `statusLine` names its script by
    /// absolute path, so a copy behaves like a link — edits to the script
    /// show up in every profile. Backfilled into existing profiles whenever
    /// the key is absent; a profile opts out with `"statusLine": null`.
    static let sharedSettingsKeys = [
        "statusLine",
    ]

    /// `settings.json` keys every profile gets, new or existing, whatever it
    /// says: no "Co-Authored-By: Claude" trailer in commits and no attribution
    /// line in pull requests (the operator's rule, for every profile).
    static let enforcedSettings: [String: Any] = [
        "attribution": ["commit": "", "pr": ""],
        "includeCoAuthoredBy": false,
    ]

    /// `dir` overrides `profile.configDir` (tests provision into a temp dir).
    public static func provision(_ profile: ClaudeProfile,
                                 dir: String? = nil,
                                 masterDir: String = ClaudeHome.master,
                                 masterGlobalConfig: String = (NSHomeDirectory() as NSString).appendingPathComponent(".claude.json")) throws {
        let fm = FileManager.default
        let dir = dir ?? profile.configDir
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])

        let globalConfig = (dir as NSString).appendingPathComponent(".claude.json")
        if !fm.fileExists(atPath: globalConfig) {
            var seed = pick(onboardingKeys, from: masterGlobalConfig)
            seed["hasCompletedOnboarding"] = true
            try write(seed, to: globalConfig)
        }

        let settings = (dir as NSString).appendingPathComponent("settings.json")
        let masterSettings = (masterDir as NSString).appendingPathComponent("settings.json")
        if !fm.fileExists(atPath: settings) {
            var seed = pick(settingsKeys + sharedSettingsKeys, from: masterSettings)
            seed["skipDangerousModePermissionPrompt"] = true
            seed.merge(enforcedSettings) { _, enforced in enforced }
            try write(seed, to: settings)
        } else if let data = fm.contents(atPath: settings),
                  var existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var changed = false
            let missing = sharedSettingsKeys.filter { existing[$0] == nil }
            let shared = pick(missing, from: masterSettings)
            if !shared.isEmpty {
                existing.merge(shared) { current, _ in current }
                changed = true
            }
            for (key, value) in enforcedSettings where !((existing[key] as AnyObject?)?.isEqual(value) ?? false) {
                existing[key] = value
                changed = true
            }
            if changed { try write(existing, to: settings) }
        }
    }

    static func pick(_ keys: [String], from path: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Any] = [:]
        for key in keys { if let v = obj[key], !(v is NSNull) { out[key] = v } }
        return out
    }

    private static func write(_ object: [String: Any], to path: String) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}
