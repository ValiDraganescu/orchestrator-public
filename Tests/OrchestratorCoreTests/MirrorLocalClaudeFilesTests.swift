import XCTest
@testable import OrchestratorCore

/// A worktree must boot the same `--agent` files and skills the main
/// checkout has, even when `.claude/` is gitignored there.
final class MirrorLocalClaudeFilesTests: XCTestCase {
    private func tmp() -> String {
        let p = NSTemporaryDirectory() + "mirror-\(UUID().uuidString)"
        try! FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }

    func testCopiesAgentsSkillsAndPromptExtensionWithoutOverwriting() throws {
        let fm = FileManager.default
        let src = tmp(), dst = tmp()
        defer { try? fm.removeItem(atPath: src); try? fm.removeItem(atPath: dst) }
        try fm.createDirectory(atPath: src + "/.claude/agents", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: src + "/.claude/skills/macos-architect/references", withIntermediateDirectories: true)
        try "agent".write(toFile: src + "/.claude/agents/my-agent.md", atomically: true, encoding: .utf8)
        try "skill".write(toFile: src + "/.claude/skills/macos-architect/SKILL.md", atomically: true, encoding: .utf8)
        try "ref".write(toFile: src + "/.claude/skills/macos-architect/references/architecture.md", atomically: true, encoding: .utf8)
        try "ext".write(toFile: src + "/.claude/prompt-extension.md", atomically: true, encoding: .utf8)
        // Pre-existing file in the target survives.
        try fm.createDirectory(atPath: dst + "/.claude/agents", withIntermediateDirectories: true)
        try "edited".write(toFile: dst + "/.claude/agents/my-agent.md", atomically: true, encoding: .utf8)

        let copied = ProjectInitializer.mirrorLocalClaudeFiles(from: src, into: dst)

        XCTAssertEqual(Set(copied.map { String($0.dropFirst(dst.count)) }), [
            "/.claude/skills/macos-architect/SKILL.md",
            "/.claude/skills/macos-architect/references/architecture.md",
            "/.claude/prompt-extension.md",
        ])
        XCTAssertEqual(try String(contentsOfFile: dst + "/.claude/agents/my-agent.md", encoding: .utf8), "edited")
        XCTAssertEqual(try String(contentsOfFile: dst + "/.claude/skills/macos-architect/references/architecture.md", encoding: .utf8), "ref")
    }

    /// The Pull Requests tab's order (`PullRequestStore.startReview`): the
    /// project's files mirrored, then the bundle fills gaps. An edited
    /// project copy of the reviewer agent is what the review worktree gets.
    @MainActor
    func testAnEditedReviewerAgentReachesTheReviewWorktree() throws {
        let fm = FileManager.default
        let project = tmp(), worktree = tmp()
        defer { try? fm.removeItem(atPath: project); try? fm.removeItem(atPath: worktree) }
        let agent = "/.claude/agents/orc-pr-reviewer.md"
        try fm.createDirectory(atPath: project + "/.claude/agents", withIntermediateDirectories: true)
        try "my own reviewer".write(toFile: project + agent, atomically: true, encoding: .utf8)

        ProjectInitializer.mirrorLocalClaudeFiles(from: project, into: worktree)
        ProjectInitializer.initialize(projectRoot: worktree)
        XCTAssertEqual(try String(contentsOfFile: worktree + agent, encoding: .utf8), "my own reviewer")
        XCTAssertTrue(fm.fileExists(atPath: worktree + "/.claude/skills/orc-commit/SKILL.md"), "the bundle still fills what's missing")
    }

    /// The Factory's stage agents were bundled defaults; init deletes them
    /// and leaves user-authored agents alone.
    @MainActor
    func testInitDeletesRetiredFactoryAgents() throws {
        let fm = FileManager.default
        let project = tmp()
        defer { try? fm.removeItem(atPath: project) }
        try fm.createDirectory(atPath: project + "/.claude/agents", withIntermediateDirectories: true)
        try "old".write(toFile: project + "/.claude/agents/orc-factory-worker.md", atomically: true, encoding: .utf8)
        try "mine".write(toFile: project + "/.claude/agents/my-agent.md", atomically: true, encoding: .utf8)

        ProjectInitializer.initialize(projectRoot: project)

        XCTAssertFalse(fm.fileExists(atPath: project + "/.claude/agents/orc-factory-worker.md"))
        XCTAssertTrue(fm.fileExists(atPath: project + "/.claude/agents/my-agent.md"))
        XCTAssertTrue(fm.fileExists(atPath: project + "/.claude/agents/orc-pr-reviewer.md"))
    }

    func testMissingSourceIsANoOp() {
        let src = tmp(), dst = tmp()
        defer { try? FileManager.default.removeItem(atPath: src); try? FileManager.default.removeItem(atPath: dst) }
        XCTAssertEqual(ProjectInitializer.mirrorLocalClaudeFiles(from: src, into: dst), [])
    }
}
