import XCTest
@testable import OrchestratorCore

/// What an agent launch carries about the project's docs: nothing until they
/// are ready, then the folder (`--add-dir`) and the block in the prompt.
final class AgentDocsLaunchTests: XCTestCase {
    var root: URL!
    var docs: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orc-agent-docs-\(UUID().uuidString.prefix(8))")
        let folder = root.appendingPathComponent("project/project-docs")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("knowledge"), withIntermediateDirectories: true)
        // A linked worktree's `.git` is a file.
        try "gitdir: ../.git/worktrees/project-docs\n".write(to: folder.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        docs = folder.path
        AgentDocsFolders.useStorage(root.appendingPathComponent("ready-folders.json"))
    }

    override func tearDownWithError() throws {
        AgentDocsFolders.onLaunch(nil)
        AgentDocsFolders.useStorage(nil)
        try? FileManager.default.removeItem(at: root)
    }

    private func writeIndex(_ text: String) throws {
        try text.write(toFile: docs + "/knowledge/INDEX.md", atomically: true, encoding: .utf8)
    }

    // MARK: The block

    func testTheBlockNamesTheFolderTheRulesAndTheIndex() throws {
        try writeIndex("# Knowledge base\n\n- [Deploy rollout](deploy-rollout.md): how a release reaches production\n")
        let block = AgentDocsPrompt.block(docsFolder: docs)
        XCTAssertTrue(block.contains(docs))
        XCTAssertTrue(block.contains("[Deploy rollout](deploy-rollout.md)"))
    }

    func testALongIndexIsCutAtAWholeLineWithAPointerToSearch() throws {
        let line = "- [Topic](topic.md): " + String(repeating: "x", count: 80)
        try writeIndex((0..<400).map { "\(line) \($0)" }.joined(separator: "\n"))
        let block = AgentDocsPrompt.block(docsFolder: docs)
        XCTAssertLessThan(block.utf16.count, AgentDocsPrompt.indexLimit + 2000)
        XCTAssertTrue(block.contains("Find the rest with `docs_kb_search`"))
        XCTAssertTrue(block.contains("\(line) 0\n"))
        XCTAssertFalse(block.contains("\(line) 399"))
        let lastEntry = block.components(separatedBy: "\n").last { $0.hasPrefix("- [Topic]") }
        XCTAssertNotNil(lastEntry?.range(of: #"x{80} \d+$"#, options: .regularExpression), "cut mid-line: \(lastEntry ?? "")")
    }

    func testWithoutAnIndexTheBlockHasNoIndexSection() {
        XCTAssertFalse(AgentDocsPrompt.block(docsFolder: docs).contains("Knowledge base index"))
    }

    func testTheExtensionIsUnchangedUntilTheDocsAreReady() {
        XCTAssertNil(AgentDocsPrompt.extended(nil, docsFolder: nil))
        XCTAssertEqual(AgentDocsPrompt.extended("house rules", docsFolder: nil), "house rules")
        let both = AgentDocsPrompt.extended("house rules", docsFolder: docs)
        XCTAssertEqual(both?.hasPrefix("house rules\n\n# Project docs"), true)
        XCTAssertEqual(AgentDocsPrompt.extended(nil, docsFolder: docs)?.hasPrefix("# Project docs"), true)
    }

    // MARK: The cached folder

    func testALaunchReadsTheCachedFolderOnlyWhileItIsADocsCheckout() throws {
        let project = UUID()
        XCTAssertNil(AgentDocsFolders.launchFolder(projectID: project))
        AgentDocsFolders.set(projectID: project, path: docs)
        XCTAssertEqual(AgentDocsFolders.launchFolder(projectID: project), docs)

        // Kept across app starts: a fresh load reads the file.
        let storage = root.appendingPathComponent("ready-folders.json")
        AgentDocsFolders.useStorage(storage)
        XCTAssertEqual(AgentDocsFolders.launchFolder(projectID: project), docs)

        try FileManager.default.removeItem(atPath: docs + "/.git")
        XCTAssertNil(AgentDocsFolders.launchFolder(projectID: project), "a folder that is no longer the checkout is not handed out")
        XCTAssertEqual(AgentDocsFolders.path(projectID: project), docs)

        AgentDocsFolders.set(projectID: project, path: nil)
        XCTAssertNil(AgentDocsFolders.path(projectID: project))
    }

    func testEveryLaunchTellsTheObserverSoTheStateIsRefreshed() {
        let project = UUID()
        let told = expectation(description: "observer")
        let session = UUID()
        AgentDocsFolders.onLaunch { launch in
            XCTAssertEqual(launch.project, project)
            XCTAssertEqual(launch.session, session)
            XCTAssertNil(launch.folder, "no docs folder is cached for this project")
            told.fulfill()
        }
        _ = AgentDocsFolders.launchFolder(projectID: project, session: session)
        wait(for: [told], timeout: 5)
    }

    // MARK: The launch commands

    func testClaudeLaunchCarriesTheDocsFolderOnlyWhenReady() throws {
        try writeIndex("- [Deploy rollout](deploy-rollout.md): how a release reaches production\n")
        let without = ClaudeTerminal.launchCommand(resumeID: nil)
        XCTAssertFalse(without.contains("--add-dir"))
        XCTAssertFalse(without.contains("# Project docs"))
        XCTAssertFalse(without.contains("--append-system-prompt"))

        let with = ClaudeTerminal.launchCommand(resumeID: nil, docsFolder: docs)
        XCTAssertTrue(with.contains("'--add-dir' '\(docs!)' '--mcp-config'"), "--add-dir is variadic: a flag must follow the folder\n\(with)")
        XCTAssertTrue(with.contains("'--append-system-prompt' '# Project docs"))
        XCTAssertTrue(with.contains("[Deploy rollout](deploy-rollout.md)"))

        XCTAssertFalse(ClaudeTerminal.launchCommand(resumeID: nil, docsFolder: "").contains("--add-dir"))
    }

    func testClaudeLaunchPutsTheDocsBlockAfterTheProjectsPromptExtension() throws {
        let project = root.appendingPathComponent("worktree").path
        try FileManager.default.createDirectory(atPath: project + "/.claude", withIntermediateDirectories: true)
        try "house rules".write(toFile: project + "/.claude/prompt-extension.md", atomically: true, encoding: .utf8)
        let command = ClaudeTerminal.launchCommand(resumeID: nil, projectDir: project, docsFolder: docs)
        XCTAssertTrue(command.contains("'--append-system-prompt' 'house rules\n\n# Project docs"))
        let plain = ClaudeTerminal.launchCommand(resumeID: nil, projectDir: project)
        XCTAssertTrue(plain.hasSuffix("'--append-system-prompt' 'house rules'"))
    }

    func testGrokLaunchCarriesTheDocsFolderOnlyWhenReady() {
        let without = GrokTerminal.launchCommand(grokPath: "grok", start: .new("s1"), agentFile: "/tmp/a.md", rules: "house rules")
        XCTAssertFalse(without.contains("--add-dir"))
        XCTAssertTrue(without.hasSuffix("'--rules' 'house rules'"))

        let with = GrokTerminal.launchCommand(grokPath: "grok", start: .new("s1"), agentFile: "/tmp/a.md", rules: "house rules", docsFolder: docs)
        XCTAssertFalse(with.contains("--add-dir"), "grok refuses to create a session with an extra folder")
        XCTAssertTrue(with.contains("'--rules' 'house rules\n\n# Project docs"))
        XCTAssertTrue(with.contains(docs!), "the rules name the folder")

        let noRules = GrokTerminal.launchCommand(grokPath: "grok", start: .new("s1"), agentFile: "/tmp/a.md", docsFolder: docs)
        XCTAssertTrue(noRules.contains("'--rules' '# Project docs"))
    }
}
