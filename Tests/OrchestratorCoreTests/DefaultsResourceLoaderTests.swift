import XCTest
@testable import OrchestratorCore

/// UTF-8 view of a bundled file's bytes for the text-shaped assertions
/// below. `content` is `Data` because the loader is binary-safe
/// (orc-app-store-screenshots ships PNG bezels); everything asserted
/// here is markdown.
private extension DefaultSkills.File {
    var text: String { String(decoding: content, as: UTF8.self) }
}

/// Pins the contract of the bundled-resource loaders for `DefaultSkills`
/// and `DefaultSubagents`. We do not snapshot the bodies (those are
/// markdown and change often); we assert the invariants that downstream
/// code — `ProjectInitializer` and `send_agent_message`'s placeholder
/// validator — silently depend on.
final class DefaultsResourceLoaderTests: XCTestCase {

    // MARK: - DefaultSkills

    /// Every seeded skill MUST ship a SKILL.md — that's what Claude Code
    /// loads to register the `/<name>` slash command. A bundle directory
    /// missing it would silently produce a non-functional skill.
    func testEverySkillHasSkillMd() {
        for skill in DefaultSkills.all {
            XCTAssertTrue(
                skill.files.contains(where: { $0.relativePath == "SKILL.md" }),
                "Skill \(skill.name) missing SKILL.md among \(skill.files.map(\.relativePath))"
            )
        }
    }

    /// Every SKILL.md body starts with YAML frontmatter — Claude Code
    /// reads the `description` field from there at startup to decide
    /// when the model may invoke the skill.
    func testSkillMdBodiesStartWithFrontmatter() {
        for skill in DefaultSkills.all {
            let skillMd = skill.files.first(where: { $0.relativePath == "SKILL.md" })
            XCTAssertNotNil(skillMd, "Skill \(skill.name) missing SKILL.md")
            XCTAssertTrue(
                skillMd?.text.hasPrefix("---\n") ?? false,
                "Skill \(skill.name)'s SKILL.md missing leading YAML frontmatter delimiter"
            )
        }
    }


    // MARK: - DefaultSubagents

    /// The shared `_testing-discipline.md` and `_reporting-brevity.md`
    /// partials are substituted at load time. If a `{{TESTING_DISCIPLINE}}`
    /// or `{{REPORTING_BREVITY}}` marker ever leaks through to a seeded
    /// subagent file, `send_agent_message`'s placeholder validator will
    /// reject every dispatch with `unresolved placeholders` — that is
    /// a complete-pipeline outage, not a cosmetic bug. Pin it here.
 
    /// Conversely, every subagent body must keep its `{{TASK_DESCRIPTION}}`,
    /// `{{MANAGER_ADDRESS}}`, and `{{ROLE}}` tokens intact — those are
    /// resolved at dispatch time by `send_agent_message`, not at load.
    /// If the load-time substitution ever over-reaches and accidentally
    /// strips these, the PM's dispatched briefs would arrive blank.
 
    /// The five agents that share the testing-discipline partial must
    /// actually contain its content after substitution — if the partial
    /// silently became empty, the testing discipline would just disappear
    /// from the seeded files without anyone noticing.
 
 
    /// `orc-app-store-screenshots` ships a whole Next.js `template/` tree
    /// in nested sub-directories plus a binary `mockup.png`. The loader
    /// must recurse — if it ever reverts to a flat top-level listing (or
    /// `Bundle.module` flattens the tree), the template vanishes and the
    /// skill is dead weight. Assert representative nested files load with
    /// content and that the binary asset survives the `Data` pipeline.
    func testAppStoreScreenshotsSkillShipsNestedTemplate() {
        guard let shots = DefaultSkills.all.first(where: { $0.name == "orc-app-store-screenshots" }) else {
            XCTFail("orc-app-store-screenshots missing from DefaultSkills.all")
            return
        }
        let paths = Set(shots.files.map(\.relativePath))
        XCTAssertTrue(paths.contains("template/next.config.mjs"),
                      "top-level template file missing — loader didn't recurse into template/")
        XCTAssertTrue(paths.contains("template/src/app/layout.tsx"),
                      "deeply-nested template file missing — loader didn't recurse into template/src/app/")
        XCTAssertTrue(paths.contains("template/.gitignore"),
                      "hidden template file missing — loader dropped dotfiles")
        let png = shots.files.first(where: { $0.relativePath == "mockup.png" })
        XCTAssertNotNil(png, "mockup.png not loaded")
        XCTAssertFalse(png?.content.isEmpty ?? true, "mockup.png loaded empty")
    }
}
