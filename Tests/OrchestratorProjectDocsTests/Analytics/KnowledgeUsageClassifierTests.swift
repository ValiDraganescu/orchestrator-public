import XCTest
@testable import OrchestratorProjectDocs

final class KnowledgeUsageClassifierTests: XCTestCase {
    typealias Outcome = KnowledgeUsageClassifier.Outcome
    typealias Classified = KnowledgeUsageClassifier.Classified

    private let project = UUID()
    private let session = UUID()

    /// A docs folder with `knowledge/a.md`, `knowledge/b.md`, `knowledge/INDEX.md`,
    /// `knowledge/deep/c.md` and `features/x/feature.md`. Its path goes through macOS's
    /// `/var` → `/private/var` symlink.
    private func fixture() -> DocsFixture {
        let f = DocsFixture(self)
        f.put("knowledge/a.md", "# A")
        f.put("knowledge/b.md", "# B")
        f.put("knowledge/INDEX.md", "# Index")
        f.put("knowledge/deep/c.md", "# C")
        f.put("features/x/feature.md", "# X")
        return f
    }

    private func use(_ tool: String, _ path: String? = nil, pattern: String? = nil, command: String? = nil, cwd: String? = nil) -> AgentToolUse {
        AgentToolUse(project: project, session: session, toolName: tool, filePath: path, pattern: pattern, command: command, cwd: cwd)
    }

    private func classify(_ tool: String, _ path: String?, pattern: String? = nil, docs: URL?) -> Outcome {
        KnowledgeUsageClassifier.classify(use(tool, path, pattern: pattern), docs: docs)
    }

    private func bash(_ command: String, cwd: String?, docs: URL?) -> Outcome {
        KnowledgeUsageClassifier.classify(use("Bash", command: command, cwd: cwd), docs: docs)
    }

    private func file(_ kind: KnowledgeUsageEvent.Kind, slug: String? = nil, query: String? = nil) -> Outcome {
        .events([Classified(kind: kind, source: .file, slug: slug, query: query)])
    }

    private func open(_ slug: String) -> Classified { Classified(kind: .open, source: .shell, slug: slug) }
    private func write(_ slug: String) -> Classified { Classified(kind: .write, source: .shell, slug: slug) }
    private func search(_ query: String) -> Classified { Classified(kind: .search, source: .shell, query: query) }

    // MARK: File tools

    func testReadOfADocumentIsAnOpenAndOfTheIndexIsINDEX() {
        let f = fixture(), k = f.docs.path + "/knowledge"
        XCTAssertEqual(classify("Read", k + "/a.md", docs: f.docs), file(.open, slug: "a"))
        XCTAssertEqual(classify("Read", k + "/INDEX.md", docs: f.docs), file(.open, slug: "INDEX"))
    }

    func testEditWriteAndMultiEditOfADocumentAreWrites() {
        let f = fixture(), k = f.docs.path + "/knowledge"
        for tool in ["Edit", "Write", "MultiEdit"] {
            XCTAssertEqual(classify(tool, k + "/b.md", docs: f.docs), file(.write, slug: "b"), tool)
        }
        // A document that does not exist yet (Write creates it) is still that document.
        XCTAssertEqual(classify("Write", k + "/new-one.md", docs: f.docs), file(.write, slug: "new-one"))
    }

    func testGrepAndGlobInTheKnowledgeFolderAreSearchesWithThePatternCutAt500() {
        let f = fixture(), k = f.docs.path + "/knowledge"
        XCTAssertEqual(classify("Grep", k, pattern: "retry", docs: f.docs), file(.search, query: "retry"))
        XCTAssertEqual(classify("Glob", k + "/deep", pattern: "*.md", docs: f.docs), file(.search, query: "*.md"))
        XCTAssertEqual(classify("Grep", k + "/a.md", pattern: "x", docs: f.docs), file(.search, query: "x"))
        XCTAssertEqual(classify("Grep", k, pattern: nil, docs: f.docs), file(.search))
        let long = String(repeating: "q", count: 800)
        XCTAssertEqual(classify("Grep", k, pattern: long, docs: f.docs), file(.search, query: String(repeating: "q", count: 500)))
        // The docs folder itself, or the project: not a search of the knowledge base.
        XCTAssertEqual(classify("Grep", f.docs.path, pattern: "x", docs: f.docs), .other)
        XCTAssertEqual(classify("Grep", "/somewhere/else", pattern: "x", docs: f.docs), .other)
        XCTAssertEqual(classify("Grep", nil, pattern: "x", docs: f.docs), .other)
    }

    func testEditsOutsideTheDocsFolderAreCodeEdits() {
        let f = fixture()
        for tool in ["Edit", "Write", "MultiEdit", "NotebookEdit"] {
            XCTAssertEqual(classify(tool, "/Users/me/project/Sources/A.swift", docs: f.docs), .codeEdit, tool)
            XCTAssertEqual(classify(tool, "/Users/me/project/Sources/A.swift", docs: nil), .codeEdit, tool)
            // No path relayed: the edit could be of a knowledge document, so it is not counted.
            XCTAssertEqual(classify(tool, nil, docs: f.docs), .other, tool)
            XCTAssertEqual(classify(tool, nil, docs: nil), .other, tool)
            XCTAssertEqual(classify(tool, "", docs: f.docs), .other, tool)
        }
        // A folder whose name only starts like the docs folder's is outside it.
        XCTAssertEqual(classify("Edit", f.docs.path + "-old/knowledge/a.md", docs: f.docs), .codeEdit)
        XCTAssertEqual(classify("Read", "/Users/me/project/Sources/A.swift", docs: f.docs), .other)
    }

    func testANilDocsFolderHasNoKnowledgeEvents() {
        let f = fixture(), k = f.docs.path + "/knowledge"
        XCTAssertEqual(classify("Read", k + "/a.md", docs: nil), .other)
        XCTAssertEqual(classify("Grep", k, pattern: "x", docs: nil), .other)
        XCTAssertEqual(classify("Edit", k + "/a.md", docs: nil), .codeEdit)
        XCTAssertEqual(bash("cat knowledge/a.md", cwd: f.docs.path, docs: nil), .other)
    }

    func testUnderTheDocsFolderButOutsideKnowledgeIsOther() {
        let f = fixture()
        for tool in ["Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "Grep"] {
            XCTAssertEqual(classify(tool, f.docs.path + "/features/x/feature.md", pattern: "x", docs: f.docs), .other, tool)
        }
        XCTAssertEqual(classify("Edit", f.docs.path + "/project.md", docs: f.docs), .other)
    }

    func testASubFolderOfKnowledgeAndOtherFilesAreNotDocuments() {
        let f = fixture(), k = f.docs.path + "/knowledge"
        for tool in ["Read", "Edit", "Write"] {
            XCTAssertEqual(classify(tool, k + "/deep/c.md", docs: f.docs), .other, tool)
            XCTAssertEqual(classify(tool, k + "/notes.txt", docs: f.docs), .other, tool)
            XCTAssertEqual(classify(tool, k + "/.hidden.md", docs: f.docs), .other, tool)
            XCTAssertEqual(classify(tool, k, docs: f.docs), .other, tool)
        }
        XCTAssertEqual(classify("NotebookEdit", k + "/a.md", docs: f.docs), .other)
    }

    func testDotDotSegmentsAreRemovedBeforeDeciding() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(classify("Read", d + "/features/../knowledge/./a.md", docs: f.docs), file(.open, slug: "a"))
        XCTAssertEqual(classify("Read", d + "/features/x/../../knowledge//b.md", docs: f.docs), file(.open, slug: "b"))
        // Out of the knowledge folder, and out of the docs folder, by `..`.
        XCTAssertEqual(classify("Read", d + "/knowledge/../features/x/feature.md", docs: f.docs), .other)
        XCTAssertEqual(classify("Edit", d + "/knowledge/../../code.swift", docs: f.docs), .codeEdit)
        // Into it from outside.
        XCTAssertEqual(classify("Edit", d + "/../docs/knowledge/a.md", docs: f.docs), file(.write, slug: "a"))
        // A docs URL that itself has `..`.
        let odd = URL(fileURLWithPath: d + "/knowledge/../")
        XCTAssertEqual(classify("Read", d + "/knowledge/a.md", docs: odd), file(.open, slug: "a"))
    }

    func testADocsFolderReachedThroughASymlinkMatchesBothSpellings() throws {
        let f = fixture()
        // The temp folder is `/var/folders/…`, really `/private/var/folders/…`.
        let given = f.docs.path
        let real = KnowledgeUsageClassifier.Resolver.realPath(given)
        XCTAssertNotEqual(given, real, "the fixture is expected under /var, a symlink to /private/var")
        XCTAssertTrue(real.hasPrefix("/private/var/"), real)
        // The agent names the file as the app named the folder, or by its real path.
        for spelling in [given, real] {
            XCTAssertEqual(classify("Read", spelling + "/knowledge/a.md", docs: f.docs), file(.open, slug: "a"), spelling)
            XCTAssertEqual(classify("Edit", spelling + "/knowledge/new.md", docs: f.docs), file(.write, slug: "new"), spelling)
            XCTAssertEqual(classify("Grep", spelling + "/knowledge", pattern: "x", docs: f.docs), file(.search, query: "x"), spelling)
            XCTAssertEqual(classify("Edit", spelling + "/features/x/feature.md", docs: f.docs), .other, spelling)
            XCTAssertEqual(bash("cat \(spelling)/knowledge/a.md", cwd: nil, docs: f.docs), .events([open("a")]), spelling)
        }
        XCTAssertEqual(classify("Read", real + "/knowledge/a.md", docs: URL(fileURLWithPath: real)), file(.open, slug: "a"))
        // The limit the contract accepts, so that a path elsewhere costs no file-system call:
        // a path through a symlink that is neither the folder as given nor its real path.
        XCTAssertEqual(classify("Read", given + "/knowledge/a.md", docs: URL(fileURLWithPath: real)), .other)

        // A symlink of our own: the app names the docs folder by the link, the agent by either.
        let link = f.docs.deletingLastPathComponent().appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.docs)
        XCTAssertEqual(classify("Read", link.path + "/knowledge/a.md", docs: link), file(.open, slug: "a"))
        XCTAssertEqual(classify("Read", real + "/knowledge/a.md", docs: link), file(.open, slug: "a"))
        XCTAssertEqual(classify("Grep", link.path + "/knowledge", pattern: "x", docs: link), file(.search, query: "x"))
        // A link inside the docs folder that leaves it is outside.
        let out = f.docs.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: out, withDestinationURL: f.docs.deletingLastPathComponent())
        XCTAssertEqual(classify("Edit", out.path + "/code.swift", docs: f.docs), .codeEdit)
    }

    func testOtherToolsAreOther() {
        let f = fixture()
        for tool in ["Task", "WebFetch", "mcp__orchestrator__docs_kb_search", "TodoWrite", ""] {
            XCTAssertEqual(classify(tool, f.docs.path + "/knowledge/a.md", docs: f.docs), .other, tool)
        }
    }

    // MARK: Bash

    func testBashReadersAreOpensForEachDocumentNamed() {
        let f = fixture(), d = f.docs.path, k = d + "/knowledge"
        XCTAssertEqual(bash("cat \(k)/a.md", cwd: "/tmp", docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("cat \(k)/a.md \(k)/b.md \(k)/a.md \(k)/INDEX.md", cwd: nil, docs: f.docs), .events([open("a"), open("b"), open("INDEX")]))
        for tool in ["head -n 20", "tail -5", "less", "more", "bat", "nl", "wc -l", "sed -n '1,40p'", "awk '{print $1}'", "open", "/bin/cat"] {
            XCTAssertEqual(bash("\(tool) \(k)/b.md", cwd: nil, docs: f.docs), .events([open("b")]), tool)
        }
        // Anything else that names a document.
        XCTAssertEqual(bash("python3 summarize.py \(k)/a.md", cwd: "/tmp", docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("jq . < \(k)/a.md", cwd: "/tmp", docs: f.docs), .events([open("a")]))
    }

    func testBashRelativePathsResolveAgainstCwdAndCd() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(bash("cat knowledge/a.md", cwd: d, docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("cat a.md ./b.md ../knowledge/INDEX.md", cwd: d + "/knowledge", docs: f.docs), .events([open("a"), open("b"), open("INDEX")]))
        XCTAssertEqual(bash("cat ../knowledge/a.md", cwd: d + "/features", docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("cat knowledge/a.md", cwd: "/tmp", docs: f.docs), .other)
        XCTAssertEqual(bash("cat knowledge/a.md", cwd: nil, docs: f.docs), .other)
        // `cd` moves the folder for what follows.
        XCTAssertEqual(bash("cd \(d) && cat knowledge/a.md", cwd: "/tmp", docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("cd \(d); cd knowledge; head b.md", cwd: "/tmp", docs: f.docs), .events([open("b")]))
        XCTAssertEqual(bash("cd /tmp && cat knowledge/a.md", cwd: d, docs: f.docs), .other)
    }

    func testBashQuotesAreRemovedAndNothingIsExpanded() {
        let f = fixture(), d = f.docs.path, k = d + "/knowledge"
        XCTAssertEqual(bash("cat \"\(k)/a.md\" '\(k)/b.md'", cwd: nil, docs: f.docs), .events([open("a"), open("b")]))
        XCTAssertEqual(bash("cat knowledge/\"a\".md", cwd: d, docs: f.docs), .events([open("a")]))
        XCTAssertEqual(bash("cat knowledge/a\\.md", cwd: d, docs: f.docs), .events([open("a")]))
        // A separator inside quotes is not one.
        XCTAssertEqual(bash("echo 'x; cat knowledge/a.md | y' ", cwd: d, docs: f.docs), .other)
        // `$VAR`, `~` and `$(…)` stay as written: no document is named.
        XCTAssertEqual(bash("cat $DOCS/knowledge/a.md", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("cat \"${DOCS}/knowledge/a.md\"", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("cat ~/knowledge/a.md", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("K=knowledge cat $K/a.md", cwd: d, docs: f.docs), .other)
        // An unclosed quote runs to the end and does not crash.
        XCTAssertEqual(bash("cat 'knowledge/a.md", cwd: d, docs: f.docs), .events([open("a")]))
    }

    func testBashSearchersAreOneSearchWithTheSegmentAsTheQuery() {
        let f = fixture(), d = f.docs.path, k = d + "/knowledge"
        XCTAssertEqual(bash("rg -n 'retry limits' knowledge", cwd: d, docs: f.docs), .events([search("rg -n 'retry limits' knowledge")]))
        XCTAssertEqual(bash("rg x knowledge | head", cwd: d, docs: f.docs), .events([search("rg x knowledge")]))
        XCTAssertEqual(bash("grep -rl deploy \(k)/a.md \(k)/b.md", cwd: nil, docs: f.docs), .events([search("grep -rl deploy \(k)/a.md \(k)/b.md")]))
        for tool in ["ag x", "ack x", "find", "fd md", "ls -la", "tree"] {
            XCTAssertEqual(bash("\(tool) \(k)", cwd: nil, docs: f.docs), .events([search("\(tool) \(k)")]), tool)
        }
        XCTAssertEqual(bash("ls && echo knowledge", cwd: k, docs: f.docs), .other, "no word names the folder")
        XCTAssertEqual(bash("ls . ; echo knowledge", cwd: k, docs: f.docs), .events([search("ls .")]))
        // Searching for the word, somewhere else.
        XCTAssertEqual(bash("rg knowledge Sources", cwd: "/tmp/project", docs: f.docs), .other)
        // A glob is not expanded: a reader over one is a look through the folder.
        XCTAssertEqual(bash("cat knowledge/*.md | wc -l", cwd: d, docs: f.docs), .events([search("cat knowledge/*.md")]))
    }

    func testBashWritersAndRedirectsAreWrites() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(bash("sed -i '' 's/a/b/' knowledge/a.md", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("sed -i.bak -e s/a/b/ knowledge/a.md knowledge/b.md", cwd: d, docs: f.docs), .events([write("a"), write("b")]))
        XCTAssertEqual(bash("sed --in-place s/a/b/ knowledge/a.md", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("echo hi | tee -a knowledge/a.md", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("mv knowledge/a.md knowledge/z.md", cwd: d, docs: f.docs), .events([write("a"), write("z")]))
        for tool in ["cp /tmp/x.md", "touch", "rm -f"] {
            XCTAssertEqual(bash("\(tool) knowledge/b.md", cwd: d, docs: f.docs), .events([write("b")]), tool)
        }
        XCTAssertEqual(bash("echo '# Title' > knowledge/new.md", cwd: d, docs: f.docs), .events([write("new")]))
        XCTAssertEqual(bash("printf x >>knowledge/a.md", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("cat knowledge/a.md > knowledge/b.md", cwd: d, docs: f.docs), .events([open("a"), write("b")]))
        XCTAssertEqual(bash("rg x knowledge > /tmp/out.txt 2>&1", cwd: d, docs: f.docs), .events([search("rg x knowledge > /tmp/out.txt 2>&1")]))
        // A redirect out of the knowledge base is not a write to it.
        XCTAssertEqual(bash("cat knowledge/a.md > /tmp/copy.md", cwd: d, docs: f.docs), .events([open("a")]))
    }

    func testBashSeveralSegmentsGiveSeveralEventsAndNeverACodeEdit() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(
            bash("ls knowledge && cat knowledge/a.md; rg foo knowledge/b.md || echo none >> knowledge/a.md", cwd: d, docs: f.docs),
            .events([search("ls knowledge"), open("a"), search("rg foo knowledge/b.md"), write("a")])
        )
        XCTAssertEqual(bash("cat $(ls knowledge)", cwd: d, docs: f.docs), .events([search("ls knowledge")]))
        // Not a code edit, whatever it writes.
        XCTAssertEqual(bash("sed -i '' s/a/b/ Sources/knowledge.swift", cwd: "/tmp/project", docs: f.docs), .other)
        XCTAssertEqual(bash("echo x > /tmp/knowledge.txt", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("mkdir -p knowledge", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("cat features/x/feature.md # knowledge/a.md", cwd: d, docs: f.docs), .other)
        // Under the docs folder but outside knowledge.
        XCTAssertEqual(bash("cat features/knowledge.md", cwd: d, docs: f.docs), .other)
        XCTAssertEqual(bash("cat knowledge/deep/c.md", cwd: d, docs: f.docs), .other)
    }

    func testBashWithoutTheTextKnowledgeOrACommandIsOther() {
        let f = fixture()
        XCTAssertEqual(bash("cat a.md", cwd: f.docs.path + "/knowledge", docs: f.docs), .other, "the hook relays only commands with the text")
        XCTAssertEqual(KnowledgeUsageClassifier.classify(use("Bash"), docs: f.docs), .other)
        XCTAssertEqual(bash("", cwd: f.docs.path, docs: f.docs), .other)
    }

    func testAThousandCharacterCommandCutMidWordIsRead() {
        let f = fixture(), d = f.docs.path
        var command = "cat knowledge/a.md && rg 'needle' knowledge && echo \""
        command += String(repeating: "x", count: 1000 - command.count)
        XCTAssertEqual(command.count, 1000)
        XCTAssertEqual(bash(command, cwd: d, docs: f.docs), .events([open("a"), search("rg 'needle' knowledge")]))
        // A segment longer than the limit: its query is cut at 500.
        let long = "rg '" + String(repeating: "y", count: 900) + "' knowledge"
        guard case .events(let found) = bash(long, cwd: d, docs: f.docs) else { return XCTFail("no events") }
        XCTAssertEqual(found.map { $0.query?.count }, [500])
        XCTAssertEqual(found.first?.query, String(long.prefix(500)))
    }

    func testAHeredocBodyIsNotCommands() {
        let f = fixture(), d = f.docs.path
        // One write of `a`; the document named inside the body is nothing.
        for opener in ["<<EOF", "<< EOF", "<<'EOF'", "<<\"EOF\"", "<<\\EOF"] {
            let command = "cat > knowledge/a.md \(opener)\n# Title\nsee knowledge/b.md\ncat knowledge/b.md; rm knowledge/b.md > knowledge/b.md\nEOF"
            XCTAssertEqual(bash(command, cwd: d, docs: f.docs), .events([write("a")]), opener)
        }
        // What follows the body is read again.
        XCTAssertEqual(bash("cat > knowledge/a.md <<EOF\nhead knowledge/b.md\nEOF\nhead knowledge/b.md", cwd: d, docs: f.docs),
                       .events([write("a"), open("b")]))
        // The rest of the opening line is still part of the command.
        XCTAssertEqual(bash("cat <<EOF | tee knowledge/a.md && cat knowledge/b.md\nknowledge/INDEX.md\nEOF", cwd: d, docs: f.docs),
                       .events([write("a"), open("b")]))
        // Only a line that is exactly the word ends it.
        XCTAssertEqual(bash("cat > /tmp/x <<EOF\n EOF\nEOF2\ncat knowledge/b.md\nEOF\ncat knowledge/a.md", cwd: d, docs: f.docs), .events([open("a")]))
        // `<<-` allows leading tabs before the word; `<<` does not.
        XCTAssertEqual(bash("cat > knowledge/a.md <<-END\n\tcat knowledge/b.md\n\t\tEND\ncat knowledge/b.md", cwd: d, docs: f.docs), .events([write("a"), open("b")]))
        XCTAssertEqual(bash("cat > knowledge/a.md <<END\n\tEND\ncat knowledge/b.md", cwd: d, docs: f.docs), .events([write("a")]))
        // Two heredocs on one line: their bodies follow in order.
        XCTAssertEqual(bash("cat <<A <<B > knowledge/a.md\ncat knowledge/b.md\nA\nrm knowledge/b.md\nB\nhead knowledge/INDEX.md", cwd: d, docs: f.docs),
                       .events([write("a"), open("INDEX")]))
    }

    func testAnUnterminatedHeredocSwallowsTheRestOfTheCommand() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(bash("cat > knowledge/a.md <<EOF\n# Title\ncat knowledge/b.md\nrm knowledge/b.md", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("cat > knowledge/a.md <<EOF", cwd: d, docs: f.docs), .events([write("a")]))
        XCTAssertEqual(bash("python3 - <<'PY'\nopen('knowledge/a.md').read()\nprint(1)", cwd: d, docs: f.docs), .other)
        // A 1000-character command cut inside the body.
        var command = "cat > knowledge/a.md <<EOF\n"
        while command.count < 1000 { command += "cat knowledge/b.md\n" }
        XCTAssertEqual(bash(String(command.prefix(1000)), cwd: d, docs: f.docs), .events([write("a")]))
    }

    func testAHereStringIsNotAHeredoc() {
        let f = fixture(), d = f.docs.path
        XCTAssertEqual(bash("cat <<< knowledge/a.md\ncat knowledge/b.md", cwd: d, docs: f.docs), .events([open("a"), open("b")]))
        XCTAssertEqual(bash("grep x <<<EOF\nhead knowledge/b.md\nEOF", cwd: d, docs: f.docs), .events([open("b")]))
    }

    func testHeredocSegments() {
        let s = ShellCommand.segments(of: "a <<X b >c\nbody | d > e\nX\nf <<<g; h <<-'Y Z'\n\tY Z\ni")
        XCTAssertEqual(s.map(\.words), [["a", "b"], ["f", "g"], ["h"], ["i"]])
        XCTAssertEqual(s.map(\.redirects), [["c"], [], [], []])
        XCTAssertEqual(s.map(\.text), ["a <<X b >c", "f <<<g", "h <<-'Y Z'", "i"])
    }

    func testShellSegments() {
        let s = ShellCommand.segments(of: "FOO=1 a 'b c' \"d \\\" e\" | f>g 2>>h; i &\n# note | x\nj\\ k <in")
        XCTAssertEqual(s.map(\.words), [["FOO=1", "a", "b c", "d \" e"], ["f", "2"], ["i"], ["j k", "in"]])
        XCTAssertEqual(s.map(\.redirects), [[], ["g", "h"], [], []])
        XCTAssertEqual(s.map(\.text), ["FOO=1 a 'b c' \"d \\\" e\"", "f>g 2>>h", "i", "j\\ k <in"])
        XCTAssertEqual(ShellCommand.segments(of: "  ;; | && "), [])
    }

    // MARK: Cost

    func testOnlyAPathUnderTheDocsFolderTouchesTheFileSystemAndTheFolderIsResolvedOnce() {
        let f = fixture(), d = f.docs.path
        let counter = UsageCounter()
        let resolver = KnowledgeUsageClassifier.Resolver { path in
            counter.add()
            return KnowledgeUsageClassifier.Resolver.realPath(path)
        }

        // Decided on strings alone, the docs folder not even resolved yet.
        for i in 0..<2_000 {
            XCTAssertEqual(resolver.classify(use("Bash", command: "swift build --product App\(i)", cwd: d), docs: f.docs), .other)
            XCTAssertEqual(resolver.classify(use("Task", "\(d)/knowledge/a.md"), docs: f.docs), .other)
            XCTAssertEqual(resolver.classify(use("Edit", "/Users/me/p/Sources/F\(i).swift"), docs: nil), .codeEdit)
            XCTAssertEqual(resolver.classify(use("Edit", "relative/F\(i).swift"), docs: f.docs), .codeEdit)
        }
        XCTAssertEqual(counter.value, 0)

        // The first path-carrying call resolves the docs folder and its knowledge folder: once.
        XCTAssertEqual(resolver.classify(use("Edit", "/Users/me/p/Sources/A.swift"), docs: f.docs), .codeEdit)
        XCTAssertEqual(counter.value, 2)

        // 10,000 calls outside the docs folder: zero file-system calls.
        for i in 0..<2_500 {
            XCTAssertEqual(resolver.classify(use("Edit", "/Users/me/p/Sources/F\(i).swift"), docs: f.docs), .codeEdit)
            XCTAssertEqual(resolver.classify(use("Read", "/Users/me/p/../p/docs/knowledge/\(i).md"), docs: f.docs), .other)
            XCTAssertEqual(resolver.classify(use("Grep", "\(d)-other/knowledge", pattern: "x"), docs: f.docs), .other)
            XCTAssertEqual(resolver.classify(use("Bash", command: "rg knowledge Sources/F\(i)", cwd: "/Users/me/p"), docs: f.docs), .other)
        }
        XCTAssertEqual(counter.value, 2)

        // Under the docs folder: one call each, and the folder is not resolved again.
        XCTAssertEqual(resolver.classify(use("Read", "\(d)/knowledge/a.md"), docs: f.docs), file(.open, slug: "a"))
        XCTAssertEqual(counter.value, 3)
        XCTAssertEqual(resolver.classify(use("Bash", command: "cat knowledge/a.md knowledge/b.md", cwd: d), docs: f.docs), .events([open("a"), open("b")]))
        XCTAssertEqual(counter.value, 5)
    }
}

/// A thread-safe count.
final class UsageCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
