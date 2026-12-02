import XCTest
@testable import OrchestratorCore

/// A project keeps up with the default skills the app ships: missing ones
/// are added, unedited older versions are updated, the user's edits stay.
final class DefaultSkillsSyncTests: XCTestCase {
    private var project = ""

    override func setUpWithError() throws {
        project = NSTemporaryDirectory() + "default-skills-sync-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: project)
    }

    private func skill(_ name: String, _ files: [String: String], executable: Set<String> = []) -> DefaultSkills.Skill {
        DefaultSkills.Skill(name: name, files: files.keys.sorted().map {
            DefaultSkills.File(relativePath: $0, content: Data(files[$0]!.utf8), isExecutable: executable.contains($0))
        })
    }

    private func path(_ relative: String) -> String { project + "/.claude/skills/" + relative }
    private func read(_ relative: String) -> String? { try? String(contentsOfFile: path(relative), encoding: .utf8) }
    private func hash(_ text: String) -> String { DefaultSkillsSync.blobHash(Data(text.utf8)) }

    func testBlobHashIsGitsHash() {
        // `git hash-object` of an empty file and of "hello\n".
        XCTAssertEqual(DefaultSkillsSync.blobHash(Data()), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
        XCTAssertEqual(hash("hello\n"), "ce013625030ba8dba906f756967f9e9ca394464a")
    }

    func testAProjectSetUpWithAnOlderSkillSetGetsTheMissingSkill() {
        let commit = skill("orc-commit", ["SKILL.md": "commit v1"])
        let first = DefaultSkillsSync.sync(projectRoot: project, skills: [commit], shippedHashes: [])
        XCTAssertEqual(first.added, [path("orc-commit/SKILL.md")])

        let supervisor = skill("orc-supervisor", ["SKILL.md": "supervise", "app.md": "the folder", "bin/run.sh": "#!/bin/sh\n"], executable: ["bin/run.sh"])
        let second = DefaultSkillsSync.sync(projectRoot: project, skills: [commit, supervisor], shippedHashes: [])
        XCTAssertEqual(Set(second.added), [path("orc-supervisor/SKILL.md"), path("orc-supervisor/app.md"), path("orc-supervisor/bin/run.sh")])
        XCTAssertEqual(second.updated, [])
        XCTAssertEqual(second.keptEdited, [])
        XCTAssertEqual(read("orc-supervisor/app.md"), "the folder")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path("orc-supervisor/bin/run.sh")))

        // Nothing left to do on the next pass.
        XCTAssertEqual(DefaultSkillsSync.sync(projectRoot: project, skills: [commit, supervisor], shippedHashes: []), .init())
    }

    func testAFileTheBundleDroppedIsRemovedOnlyWhenNobodyEditedIt() {
        let v1 = skill("orc-supervisor", ["SKILL.md": "see app.md", "app.md": "the folder", "extra.md": "extra v1"])
        DefaultSkillsSync.sync(projectRoot: project, skills: [v1], shippedHashes: [])
        // The user edits one dropped file and adds a file of their own.
        try? "my notes".write(toFile: path("orc-supervisor/extra.md"), atomically: true, encoding: .utf8)
        try? "mine".write(toFile: path("orc-supervisor/own.md"), atomically: true, encoding: .utf8)

        let v2 = skill("orc-supervisor", ["SKILL.md": "see docs.md", "docs.md": "the folder"])
        let hashes: Set<String> = [hash("see app.md"), hash("the folder"), hash("extra v1")]
        let outcome = DefaultSkillsSync.sync(projectRoot: project, skills: [v2], shippedHashes: hashes)
        XCTAssertEqual(outcome.removed, [path("orc-supervisor/app.md")])
        XCTAssertEqual(outcome.added, [path("orc-supervisor/docs.md")])
        XCTAssertEqual(outcome.updated, [path("orc-supervisor/SKILL.md")])
        XCTAssertNil(read("orc-supervisor/app.md"))
        XCTAssertEqual(read("orc-supervisor/docs.md"), "the folder")
        XCTAssertEqual(read("orc-supervisor/extra.md"), "my notes")
        XCTAssertEqual(read("orc-supervisor/own.md"), "mine")
        // Nothing left to do on the next pass; the user's two files stay.
        XCTAssertEqual(DefaultSkillsSync.sync(projectRoot: project, skills: [v2], shippedHashes: hashes), .init())
    }

    func testAnUneditedOutdatedCopyIsUpdated() {
        DefaultSkillsSync.sync(projectRoot: project, skills: [skill("orc-commit", ["SKILL.md": "commit v1", "notes.md": "notes v1"])], shippedHashes: [])
        let next = skill("orc-commit", ["SKILL.md": "commit v2", "notes.md": "notes v1"])
        let outcome = DefaultSkillsSync.sync(projectRoot: project, skills: [next], shippedHashes: [hash("commit v1"), hash("notes v1")])
        XCTAssertEqual(outcome.updated, [path("orc-commit/SKILL.md")])
        XCTAssertEqual(outcome.added, [])
        XCTAssertEqual(outcome.keptEdited, [])
        XCTAssertEqual(read("orc-commit/SKILL.md"), "commit v2")
    }

    func testAUserEditedCopyIsLeftAlone() {
        DefaultSkillsSync.sync(projectRoot: project, skills: [skill("orc-commit", ["SKILL.md": "commit v1", "notes.md": "notes v1"])], shippedHashes: [])
        try? "commit v1, my way".write(toFile: path("orc-commit/SKILL.md"), atomically: true, encoding: .utf8)
        let next = skill("orc-commit", ["SKILL.md": "commit v2", "notes.md": "notes v2"])
        let shipped: Set<String> = [hash("commit v1"), hash("notes v1")]

        let outcome = DefaultSkillsSync.sync(projectRoot: project, skills: [next], shippedHashes: shipped)
        XCTAssertEqual(outcome.keptEdited, [path("orc-commit/SKILL.md")])
        XCTAssertEqual(outcome.updated, [path("orc-commit/notes.md")], "the unedited sibling still updates")
        XCTAssertEqual(read("orc-commit/SKILL.md"), "commit v1, my way")
        XCTAssertEqual(read("orc-commit/notes.md"), "notes v2")

        // Force Re-initialize is the one way to replace an edit.
        let forced = DefaultSkillsSync.sync(projectRoot: project, skills: [next], shippedHashes: shipped, overwriteEdited: true)
        XCTAssertEqual(forced.updated, [path("orc-commit/SKILL.md")])
        XCTAssertEqual(read("orc-commit/SKILL.md"), "commit v2")
    }

    /// Without this a changed skill would count as "edited" in every
    /// project and never update (`scripts/skill-hashes.sh`, `make lint`).
    func testEveryBundledSkillFileIsARecordedShippedVersion() {
        XCTAssertFalse(DefaultSkills.shippedHashes.isEmpty)
        for skill in DefaultSkills.all {
            for file in skill.files {
                XCTAssertTrue(DefaultSkills.shippedHashes.contains(DefaultSkillsSync.blobHash(file.content)),
                              "\(skill.name)/\(file.relativePath) is not in shipped-hashes.txt: run scripts/skill-hashes.sh")
            }
        }
    }

    @MainActor
    func testInitializeRestoresAMissingBundledSkillAndKeepsAnEdit() throws {
        ProjectInitializer.initialize(projectRoot: project)
        try FileManager.default.removeItem(atPath: path("orc-supervisor"))
        try "mine".write(toFile: path("orc-commit/SKILL.md"), atomically: true, encoding: .utf8)

        let written = ProjectInitializer.initialize(projectRoot: project)
        XCTAssertTrue(written.contains(path("orc-supervisor/SKILL.md")))
        XCTAssertFalse(written.contains(path("orc-commit/SKILL.md")))
        XCTAssertEqual(read("orc-commit/SKILL.md"), "mine")
    }

    func testBackgroundSyncSkipsFoldersTheAppNeverSetUp() throws {
        XCTAssertTrue(DefaultSkillsSync.shouldSync(project, onlyInitialized: false))
        XCTAssertFalse(DefaultSkillsSync.shouldSync(project, onlyInitialized: true))
        XCTAssertFalse(DefaultSkillsSync.shouldSync(project + "/gone", onlyInitialized: false))
        try FileManager.default.createDirectory(atPath: project + "/.claude/skills", withIntermediateDirectories: true)
        XCTAssertTrue(DefaultSkillsSync.shouldSync(project, onlyInitialized: true))
    }
}
