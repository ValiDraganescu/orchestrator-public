import XCTest
@testable import OrchestratorProjectDocs

/// What a migration leaves behind in the code, on a repository shaped like shopfront at its
/// migration commit (31c2f238): a project-local supervisor skill with a Node app, a gate
/// script that runs it, CLAUDE.md importing the index, tests that read a design file, and
/// many comments that only name a contract.
final class DocsLeftoversTests: XCTestCase {
    private var fixture: GitFixture!

    override func setUp() async throws {
        fixture = try GitFixture()
        try fixture.makeLegacyDocs()
        try fixture.write("docs/knowledge/INDEX.md", "# Knowledge base\n")
        try fixture.write("docs/features/analytics-v3/design/shared.js", "var x = 1;\n")
        try fixture.write("CLAUDE.md", """
        # Project

        `docs/knowledge/` is what this project knows about itself.
        - Search: `node .claude/skills/supervisor/app/kb.mjs search <words>`.
        - Rules: `.claude/skills/supervisor/knowledge.md`. The gate runs `kb.mjs check`.

        @docs/knowledge/INDEX.md

        """)
        try fixture.write(".claude/skills/supervisor/SKILL.md", "Features live in docs/features/<feature>/.\n")
        try fixture.write(".claude/skills/supervisor/app/kb.mjs", "const dir = path.join(root, \"docs/knowledge/\");\n")
        try fixture.write(".claude/skills/supervisor/project.md", "# Profile\n")
        try fixture.write("scripts/check.sh", """
        #!/bin/bash
        # Feature Management App in .claude/skills/supervisor
        step "supervisor: app tests" in_dir .claude/skills/supervisor/app node --test
        step "knowledge: links" node .claude/skills/supervisor/app/kb.mjs check

        """)
        try fixture.write("CMS/src/lib/analytics/fixture-site.test.ts", """
        /** The design's fixture (docs/features/analytics-v3/contract.md §3). */
        import vm from "node:vm";
        vm.runInContext(readFileSync(new URL("../../../../docs/features/analytics-v3/design/shared.js", import.meta.url), "utf8"), context);

        """)
        try fixture.write("PM/src/design-fixture.ts", """
        const source = readFileSync(new URL("../../docs/features/analytics-v3/design/shared.js", import.meta.url), "utf8");
        const other = readFileSync(new URL("../../docs/features/analytics-v3/design/shared.js", import.meta.url), "utf8");

        """)
        try fixture.write("PM/src/loader.py", "text = open('docs/issues/tasks.md').read()\n")
        try fixture.write("CMS/src/routes.ts", "/** The route table (docs/features/plain-html/contract-v2.md D-v2-4). */\nexport const routes = [];\n")
        try fixture.write("CMS/src/error.ts", "throw new Error(`Bad installation (docs/features/apex-front/contract.md section 10)`);\n")
        try fixture.write("CMS/README.md", "See the [knowledge base](../docs/knowledge/INDEX.md) and `import x from \"docs/features/a/b.js\"`.\n")
        try fixture.write(".github/workflows/deploy.yml", "# Release (docs/knowledge/releases.md)\nname: Deploy\n")
        try fixture.write("src/unrelated.ts", "const docs = \"docs/adr/0001.md\";\n")
        try fixture.commitCode("the project before its docs moved")
    }

    override func tearDown() { fixture = nil }

    func testNothingIsReportedBeforeAMigrationAndTheScanWritesNothing() async throws {
        let migrated = await fixture.checkout.wasMigrated(mainCheckout: fixture.repo)
        XCTAssertFalse(migrated)
        let before = try fixture.snapshot()
        _ = await fixture.checkout.leftovers(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.snapshot(), before)
    }

    func testAfterAMigrationTheLeftoversAreListedByKind() async throws {
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        let before = try fixture.snapshot()
        let migrated = await fixture.checkout.wasMigrated(mainCheckout: fixture.repo)
        XCTAssertTrue(migrated)

        let left = await fixture.checkout.leftovers(mainCheckout: fixture.repo)
        XCTAssertEqual(try fixture.snapshot(), before, "report only")
        XCTAssertEqual(left.legacyFolder, "docs")
        XCTAssertEqual(left.scanned, "the working tree")

        // Read a docs file: the three code files, with the lines; first in the list.
        XCTAssertEqual(left.readers.map(\.path), ["CMS/src/lib/analytics/fixture-site.test.ts", "PM/src/design-fixture.ts", "PM/src/loader.py"])
        XCTAssertEqual(left.readers.map(\.readingLines), [[3], [1, 2], [1]])
        XCTAssertEqual(left.mentions.first?.lines, [1, 3], "the comment line is a mention, not a read")
        XCTAssertEqual(Array(left.mentions.prefix(3).map(\.path)), left.readers.map(\.path))

        // Mentions that read nothing: comments, an error message, prose (even with an import in it).
        XCTAssertEqual(left.mentions.filter { !$0.readsFile }.map(\.path),
                       [".github/workflows/deploy.yml", "CLAUDE.md", "CMS/README.md", "CMS/src/error.ts", "CMS/src/routes.ts"])
        XCTAssertFalse(left.mentions.contains { $0.path == "src/unrelated.ts" })
        XCTAssertFalse(left.mentions.contains { $0.path.hasPrefix(".claude/skills/supervisor/") }, "the skill is its own item")
        XCTAssertFalse(left.mentions.contains { $0.path.hasPrefix("project-docs/") })

        // CLAUDE.md's import, apart from its other mention (line 3).
        XCTAssertEqual(left.imports, ["CLAUDE.md"])
        XCTAssertEqual(left.mentions.first { $0.path == "CLAUDE.md" }?.lines, [3])

        // The project-local skill and what names it.
        XCTAssertEqual(left.supervisorSkill, .init(path: ".claude/skills/supervisor", trackedFiles: 3))
        XCTAssertEqual(left.skillMentions.map(\.path), ["CLAUDE.md", "scripts/check.sh"])
        XCTAssertEqual(left.skillMentions.last?.lines, [2, 3, 4])
        XCTAssertFalse(left.isEmpty)
    }

    /// A cleanup under way in the working tree counts before it is committed; from another
    /// branch the default branch itself is read.
    func testTheWorkingTreeIsReadOnTheDefaultBranchElseTheBranch() async throws {
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        try fixture.write("PM/src/loader.py", "text = open('project-docs/issues/tasks.md').read()\n")
        try fixture.write("CLAUDE.md", "# Project\n")
        try fixture.git("rm", "-r", "-q", ".claude/skills/supervisor")
        var left = await fixture.checkout.leftovers(mainCheckout: fixture.repo)
        XCTAssertEqual(left.readers.map(\.path), ["CMS/src/lib/analytics/fixture-site.test.ts", "PM/src/design-fixture.ts"])
        XCTAssertEqual(left.imports, [])
        XCTAssertNil(left.supervisorSkill)
        XCTAssertEqual(left.skillMentions.map(\.path), ["scripts/check.sh"])

        try fixture.git("stash", "-q")
        try fixture.git("checkout", "-q", "-b", "feature")
        try fixture.git("rm", "-r", "-q", "CMS", "PM", "scripts", ".github")
        try fixture.git("commit", "-q", "-m", "feature: drop them here only")
        left = await fixture.checkout.leftovers(mainCheckout: fixture.repo)
        XCTAssertEqual(left.scanned, "main")
        XCTAssertEqual(left.readers.count, 3)
        XCTAssertEqual(left.imports, ["CLAUDE.md"])
        XCTAssertEqual(left.supervisorSkill?.trackedFiles, 3)
    }

    func testACleanProjectHasNoLeftovers() async throws {
        try await fixture.checkout.migrate(mainCheckout: fixture.repo)
        try fixture.git("rm", "-r", "-q", "CMS", "PM", "scripts", ".github", ".claude", "CLAUDE.md")
        try fixture.commit("clean up after the docs moved")
        let left = await fixture.checkout.leftovers(mainCheckout: fixture.repo)
        XCTAssertTrue(left.isEmpty, "\(left)")
    }

    func testTheReadsAFileGuess() {
        let needles = ["docs/features/", "docs/knowledge/", "docs/issues/"]
        func reads(_ line: String, _ path: String = "a.ts") -> Bool { DocsCheckout.readsFile(line, path: path, needles: needles) }
        XCTAssertTrue(reads(#"import spec from "../docs/features/x/spec.json";"#))
        XCTAssertTrue(reads(#"const a = require('../../docs/features/x/shared.js')"#, "a.js"))
        XCTAssertTrue(reads(#"  fs.readFileSync(path.join(root, "docs/knowledge/INDEX.md"))"#, "a.mjs"))
        XCTAssertTrue(reads(#"let text = try String(contentsOf: root.appendingPathComponent("docs/issues/tasks.md"))"#, "a.swift"))
        XCTAssertTrue(reads("  cat docs/knowledge/INDEX.md | head", "gate.sh"))
        XCTAssertTrue(reads("        run: node docs/features/x/check.mjs", "ci.yml"))
        XCTAssertFalse(reads(#"const a = readFileSync("project-docs/features/x/a.js")"#), "the new folder is not the old one")
        XCTAssertEqual(DocsCheckout.occurrences(of: needles, in: "see project-docs/knowledge/a.md and mydocs/issues/x").count, 0)
        XCTAssertFalse(reads(#" * Contract: docs/features/x/contract.md (import it)"#))
        XCTAssertFalse(reads(#"// readFileSync("docs/features/x/a.js")"#))
        XCTAssertFalse(reads(#"const message = "see docs/features/x/contract.md";"#))
        XCTAssertFalse(reads(#"import x from "./local"; // docs/features/x/contract.md"#))
        XCTAssertFalse(reads(#"import x from "docs/features/x/a.js""#, "README.md"))
    }
}
