import Foundation
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Claude profiles: a project's Claudes run with `CLAUDE_CONFIG_DIR` set to
/// its profile dir. Covers slugging, the launch-command prefix, profile-aware
/// transcript lookup, provisioning (onboarding acks only — never the account)
/// and the additive `claudeProfileID` persistence field.
final class ClaudeProfileTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-profiles-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: Slugs + paths

    func testSlugIsLowercaseDashedAndUnique() {
        let none: (String) -> Bool = { _ in false }
        XCTAssertEqual(ClaudeProfile.makeSlug(for: "Work Account", taken: [], existsOnDisk: none), "work-account")
        XCTAssertEqual(ClaudeProfile.makeSlug(for: "  Ça va / Client #2 ", taken: [], existsOnDisk: none), "a-va-client-2")
        XCTAssertEqual(ClaudeProfile.makeSlug(for: "!!!", taken: [], existsOnDisk: none), "profile")
        XCTAssertEqual(ClaudeProfile.makeSlug(for: "Work", taken: ["work"], existsOnDisk: none), "work-2")
        // A dir already on disk (another app namespace's profile) is taken too —
        // two profiles sharing a dir would share a login.
        XCTAssertEqual(ClaudeProfile.makeSlug(for: "Work", taken: [], existsOnDisk: { $0 == "work" }), "work-2")
    }

    func testProfileDirLivesUnderClaudeProfiles() {
        let p = ClaudeProfile(name: "Work", slug: "work")
        XCTAssertEqual(p.configDir, NSHomeDirectory() + "/.claude-profiles/work")
        XCTAssertEqual(p.shellAlias, "alias claude-work='CLAUDE_CONFIG_DIR=~/.claude-profiles/work claude'")
    }

    // MARK: Launch command

    func testLaunchCommandWithoutProfileIsUnchanged() {
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil)
        XCTAssertTrue(cmd.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 'claude'"), cmd)
        XCTAssertFalse(cmd.contains("CLAUDE_CONFIG_DIR"), cmd)
    }

    func testLaunchCommandPrefixesQuotedConfigDir() {
        let cmd = ClaudeTerminal.launchCommand(resumeID: "abc", agent: "w",
                                               configDir: "/Users/x/.claude-profiles/it's")
        XCTAssertTrue(cmd.hasPrefix("env CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1 CLAUDE_CONFIG_DIR='/Users/x/.claude-profiles/it'\\''s' 'claude' '--resume' 'abc'"), cmd)
        XCTAssertTrue(cmd.contains("'--agent' 'w'"), cmd)
    }

    /// The prefix must actually reach the process when run through a shell —
    /// that is how both the PTY and `orc adopt` execute it.
    func testLaunchCommandPrefixReachesTheProcessEnvironment() throws {
        let dir = tmp.appendingPathComponent("with space").path
        let cmd = ClaudeTerminal.launchCommand(resumeID: nil, configDir: dir)
        // Swap the binary for a probe that prints its env var.
        let probe = cmd.replacingOccurrences(of: "'claude'", with: "sh -c 'printf %s \"$CLAUDE_CONFIG_DIR\"' --")
        // Plain (the PTY) and behind `exec` (`orc adopt`), under sh and zsh:
        // `exec VAR=x cmd` treats the assignment as the program name.
        for shell in ["/bin/sh", "/bin/zsh"] {
            for script in [probe, "exec \(probe)"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: shell)
                p.arguments = ["-c", script]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = Pipe()
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                XCTAssertEqual(String(decoding: data, as: UTF8.self), dir, "\(shell) -c \(script)")
            }
        }
    }

    // MARK: Transcripts follow the profile

    func testResumeLooksInTheProfilesProjectsDir() throws {
        let cwd = "/Users/x/git/my_app"
        let profileDir = tmp.appendingPathComponent("profile").path
        let transcript = ClaudeHome.transcriptPath(configDir: profileDir, cwd: cwd, sessionID: "s1")
        XCTAssertEqual(transcript, profileDir + "/projects/-Users-x-git-my-app/s1.jsonl")
        XCTAssertNil(ClaudeTerminal.resolveResumeID(persistedID: "s1", cwd: cwd, configDir: profileDir))
        try FileManager.default.createDirectory(atPath: (transcript as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: transcript, contents: Data())
        XCTAssertEqual(ClaudeTerminal.resolveResumeID(persistedID: "s1", cwd: cwd, configDir: profileDir), "s1")
        XCTAssertEqual(ClaudeHome.transcriptPath(configDir: nil, cwd: cwd, sessionID: "s1"),
                       NSHomeDirectory() + "/.claude/projects/-Users-x-git-my-app/s1.jsonl")
    }

    func testEnvironmentSetsOrClearsConfigDir() {
        let with = Shell.defaultEnvironment(projectSocketPath: "/tmp/s.sock", claudeConfigDir: "/p/dir")
        XCTAssertTrue(with.contains("CLAUDE_CONFIG_DIR=/p/dir"))
        let without = Shell.defaultEnvironment(projectSocketPath: "/tmp/s.sock")
        XCTAssertFalse(without.contains { $0.hasPrefix("CLAUDE_CONFIG_DIR=") })
    }

    // MARK: Provisioning

    func testProvisionSeedsOnboardingButNeverTheAccount() throws {
        let master = tmp.appendingPathComponent("master")
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let masterJSON = master.appendingPathComponent(".claude.json")
        try JSONSerialization.data(withJSONObject: [
            "hasCompletedOnboarding": true,
            "lastOnboardingVersion": "2.1.277",
            "oauthAccount": ["emailAddress": "me@x.com"],
            "userID": "secret",
            "mcpServers": ["x": [:]],
            "projects": ["/a": [:]],
        ]).write(to: masterJSON)
        try JSONSerialization.data(withJSONObject: [
            "theme": "dark",
            "permissions": ["allow": ["Bash"]],
            "model": "opus",
        ]).write(to: master.appendingPathComponent("settings.json"))

        let dir = tmp.appendingPathComponent("profile").path
        let profile = ClaudeProfile(name: "Work", slug: "work")
        try ClaudeProfileProvisioner.provision(profile, dir: dir, masterDir: master.path,
                                               masterGlobalConfig: masterJSON.path)

        let global = try XCTUnwrap(json(dir + "/.claude.json"))
        XCTAssertEqual(global["hasCompletedOnboarding"] as? Bool, true)
        XCTAssertEqual(global["lastOnboardingVersion"] as? String, "2.1.277")
        for leaked in ["oauthAccount", "userID", "mcpServers", "projects"] {
            XCTAssertNil(global[leaked], "\(leaked) must not be copied into a profile")
        }
        let settings = try XCTUnwrap(json(dir + "/settings.json"))
        XCTAssertEqual(settings["theme"] as? String, "dark")
        XCTAssertEqual(settings["skipDangerousModePermissionPrompt"] as? Bool, true)
        XCTAssertNil(settings["permissions"])
        XCTAssertNil(settings["model"])

        // Seed-once: the profile's own edits survive a re-provision.
        try JSONSerialization.data(withJSONObject: ["theme": "light"])
            .write(to: URL(fileURLWithPath: dir + "/settings.json"))
        try ClaudeProfileProvisioner.provision(profile, dir: dir, masterDir: master.path,
                                               masterGlobalConfig: masterJSON.path)
        XCTAssertEqual(try XCTUnwrap(json(dir + "/settings.json"))["theme"] as? String, "light")
    }

    func testProvisionSharesTheStatusLineAndBackfillsExistingProfiles() throws {
        let master = tmp.appendingPathComponent("master")
        try FileManager.default.createDirectory(at: master, withIntermediateDirectories: true)
        let statusLine: [String: Any] = ["type": "command", "command": "sh /m/statusline.sh"]
        try JSONSerialization.data(withJSONObject: ["statusLine": statusLine, "model": "opus"])
            .write(to: master.appendingPathComponent("settings.json"))
        let none = tmp.appendingPathComponent("none.json").path
        let profile = ClaudeProfile(name: "P", slug: "p")

        // Fresh profile: seeded.
        let fresh = tmp.appendingPathComponent("fresh").path
        try ClaudeProfileProvisioner.provision(profile, dir: fresh, masterDir: master.path, masterGlobalConfig: none)
        XCTAssertEqual(try XCTUnwrap(json(fresh + "/settings.json"))["statusLine"] as? NSDictionary, statusLine as NSDictionary)

        // Existing profile without one: backfilled, its own keys kept, nothing else copied.
        let old = tmp.appendingPathComponent("old").path
        try FileManager.default.createDirectory(atPath: old, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["theme": "light"])
            .write(to: URL(fileURLWithPath: old + "/settings.json"))
        try ClaudeProfileProvisioner.provision(profile, dir: old, masterDir: master.path, masterGlobalConfig: none)
        let backfilled = try XCTUnwrap(json(old + "/settings.json"))
        XCTAssertEqual(backfilled["statusLine"] as? NSDictionary, statusLine as NSDictionary)
        XCTAssertEqual(backfilled["theme"] as? String, "light")
        XCTAssertNil(backfilled["model"])

        // A profile's own status line (or an explicit null opt-out) wins.
        try JSONSerialization.data(withJSONObject: ["statusLine": NSNull()])
            .write(to: URL(fileURLWithPath: old + "/settings.json"))
        try ClaudeProfileProvisioner.provision(profile, dir: old, masterDir: master.path, masterGlobalConfig: none)
        XCTAssertTrue(try XCTUnwrap(json(old + "/settings.json"))["statusLine"] is NSNull)
    }

    /// The operator's rule: no Claude co-author trailer or PR attribution from any profile,
    /// a new one or one that had them switched on.
    func testEveryProfileHasCommitAttributionOff() throws {
        let none = tmp.appendingPathComponent("none.json").path
        let master = tmp.appendingPathComponent("master").path
        let profile = ClaudeProfile(name: "P", slug: "p")
        let fresh = tmp.appendingPathComponent("fresh").path
        try ClaudeProfileProvisioner.provision(profile, dir: fresh, masterDir: master, masterGlobalConfig: none)
        let old = tmp.appendingPathComponent("old").path
        try FileManager.default.createDirectory(atPath: old, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["theme": "light", "includeCoAuthoredBy": true,
                                                   "attribution": ["commit": "Co-Authored-By: Claude"]])
            .write(to: URL(fileURLWithPath: old + "/settings.json"))
        try ClaudeProfileProvisioner.provision(profile, dir: old, masterDir: master, masterGlobalConfig: none)
        for dir in [fresh, old] {
            let settings = try XCTUnwrap(json(dir + "/settings.json"))
            XCTAssertEqual(settings["attribution"] as? NSDictionary, ["commit": "", "pr": ""] as NSDictionary, dir)
            XCTAssertEqual(settings["includeCoAuthoredBy"] as? Bool, false, dir)
        }
        XCTAssertEqual(try XCTUnwrap(json(old + "/settings.json"))["theme"] as? String, "light")
    }

    func testProvisionWithoutMasterConfigStillSkipsOnboarding() throws {
        let dir = tmp.appendingPathComponent("p").path
        try ClaudeProfileProvisioner.provision(ClaudeProfile(name: "P", slug: "p"), dir: dir,
                                               masterDir: tmp.appendingPathComponent("none").path,
                                               masterGlobalConfig: tmp.appendingPathComponent("none.json").path)
        XCTAssertEqual(try XCTUnwrap(json(dir + "/.claude.json"))["hasCompletedOnboarding"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(json(dir + "/settings.json"))["skipDangerousModePermissionPrompt"] as? Bool, true)
    }

    // MARK: Auth status

    func testAuthStatusParsing() {
        let inData = Data(#"{"loggedIn":true,"email":"a@b.c","orgName":"Acme","subscriptionType":"max"}"#.utf8)
        let s = ClaudeProfileStatus.parse(inData)
        XCTAssertEqual(s?.state, .loggedIn)
        XCTAssertEqual(s?.summary, "a@b.c · Acme · max")
        XCTAssertEqual(ClaudeProfileStatus.parse(Data(#"{"loggedIn":false,"authMethod":"none"}"#.utf8))?.state, .loggedOut)
        XCTAssertNil(ClaudeProfileStatus.parse(Data("nope".utf8)))
    }

    // MARK: Persistence

    func testClaudeProfileIDIsAdditiveOnRoot() throws {
        let legacy = #"{"id":"\#(UUID().uuidString)","cwd":"/tmp/p","children":[]}"#
        XCTAssertNil(try JSONDecoder().decode(PersistedRootV5.self, from: Data(legacy.utf8)).claudeProfileID)

        let pid = UUID()
        let root = PersistedRootV5(id: UUID(), cwd: "/tmp/p", claudeProfileID: pid)
        let back = try JSONDecoder().decode(PersistedRootV5.self, from: JSONEncoder().encode(root))
        XCTAssertEqual(back.claudeProfileID, pid)
    }

    private func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
