import XCTest
@testable import OrchestratorProjectDocs

/// "The features whose docs mention this page's path": the web app's rule (`project-tree.mjs`),
/// checked case by case and against the web app's own regular expression run in `node`.
final class ProjectTreeMentionsTests: XCTestCase {
    /// (path, text, mentioned): one line per edge of the rule.
    static let cases: [(String, String, Bool)] = [
        ("/sites", "/sites", true),
        ("/sites", "open /sites to see them", true),
        ("/sites", "open `/sites`.", true),
        ("/sites", "(/sites)", true),
        ("/sites", "<a href=\"/sites\">", true),
        ("/sites", "see /sites, then", true),
        ("/sites", "ends with /sites", true),
        ("/sites", "line\n/sites\nline", true),
        ("/sites", "/sites.", true),                       // a full stop may follow…
        ("/sites", "/sites.tsx", true),                    // …so a file extension does too, as in the web app
        ("/sites", "/sites/new", false),                   // a longer path
        ("/sites", "/sites-old", false),
        ("/sites", "/sites_old", false),
        ("/sites", "/sites2", false),
        ("/sites", "/sitesmap", false),
        ("/sites", "app/sites", false),                    // part of a longer path before it
        ("/sites", "example.com/sites", false),
        ("/sites", "src./sites", false),
        ("/sites", "x-/sites", false),
        ("/sites", "_/sites", false),
        ("/sites", "9/sites", false),
        ("/sites", "//sites", false),
        ("/sites", "é/sites", true),                       // \\w is ASCII: any other letter is no path character
        ("/sites", "/sitesé", true),
        ("/sites", "→/sites←", true),
        ("/sites", "/Sites", false),                       // case matters
        ("/sites", "/sites/new and then /sites again", true), // a later occurrence counts
        ("/sites", "app/sites /sites/x x/sites", false),
        ("/sites/[id]/pages", "the list at /sites/[id]/pages shows", true),
        ("/sites/[id]/pages", "/sites/[id]/pages/new", false),
        ("/sites/[id]/pages", "/sites/1/pages", false),    // brackets are literal, not a character class
        ("/[[...slug]]", "served by /[[...slug]] only", true),
        ("/a.b", "/a.b", true),
        ("/a.b", "/aXb", false),                           // a dot is literal
        ("/a+b", "/a+b", true),
        ("/robots.txt", "GET /robots.txt", true),
        ("/robots.txt", "/robots.txt.bak", true),
        ("/api/(x)|y", "see /api/(x)|y", true),
        ("/price$", "at /price$ today", true),
        ("/", "anything / at all", false),                 // the entry point's own page is never matched
        ("", "anything", false),
        ("/sites", "", false),
    ]

    func testTheRuleCaseByCase() {
        for (path, text, expected) in Self.cases {
            XCTAssertEqual(ProjectTreeMentions.mentions(path, in: text), expected, "\(path) in \(text.debugDescription)")
        }
    }

    /// The same cases, and a few thousand generated ones, through the web app's expression.
    func testTheRuleAgreesWithTheWebAppsRegularExpression() throws {
        let node = try TreeFixture.requireNode()
        let fixture = TreeFixture(self)
        var cases = Self.cases.map { ($0.0, $0.1) }
        // Every pair of neighbours around a few paths, from an alphabet of the characters that matter.
        let alphabet = ["", "a", "Z", "7", "_", "/", ".", "-", " ", "\n", "\t", "`", "\"", ")", "(", ",", ":", "#", "é", "→", "\u{1F600}"]
        for path in ["/sites", "/a/[id]", "/x.y", "/[[...slug]]"] {
            for before in alphabet {
                for after in alphabet {
                    cases.append((path, before + path + after))
                    cases.append((path, "x" + path + "/y " + before + path + after))
                }
            }
        }
        let input = fixture.put("cases.json", String(decoding: try JSONSerialization.data(withJSONObject: cases.map { [$0.0, $0.1] }), as: UTF8.self), in: fixture.root)
        // `mentions` exactly as project-tree.mjs has it, with `texts` of one feature.
        let script = fixture.put("rule.mjs", #"""
        import { readFileSync, writeFileSync } from "node:fs";
        const cases = JSON.parse(readFileSync(process.argv[2], "utf8"));
        const out = cases.map(([path, text]) => {
          const texts = [{ id: "f", title: "F", text }];
          const mentions = (path) => !path || path === "/" ? [] : texts.filter((t) => new RegExp(`(^|[^\\w/.-])${path.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?=$|[^\\w/-])`).test(t.text)).map((t) => ({ id: t.id, title: t.title }));
          return mentions(path).length > 0;
        });
        writeFileSync(process.argv[3], JSON.stringify(out));
        """#, in: fixture.root)
        let output = fixture.root.appendingPathComponent("answers.json")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path, input.path, output.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let answers = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [Bool])
        XCTAssertEqual(answers.count, cases.count)
        XCTAssertGreaterThan(cases.count, 3000)
        var differences = 0
        for (index, (path, text)) in cases.enumerated() where ProjectTreeMentions.mentions(path, in: text) != answers[index] {
            differences += 1
            if differences <= 10 { XCTFail("\(path) in \(text.debugDescription): node says \(answers[index])") }
        }
        XCTAssertEqual(differences, 0)
        // The hand-written expectations are what node says too.
        for (index, expected) in Self.cases.map(\.2).enumerated() {
            XCTAssertEqual(answers[index], expected, "\(Self.cases[index].0) in \(Self.cases[index].1.debugDescription)")
        }
    }

    func testFeaturesAreReadFromTheirMarkdownAndHTMLAtAnyDepth() {
        let fixture = TreeFixture(self)
        fixture.feature("alpha", title: "Alpha", started: "2026-01-02", files: [
            "tasks.md": "Build /alpha/one.",
            "design/01-screen.html": "<a href='/shared'>",
            "verified/v1/notes.md": "/deep/page works",
            "comments.json": "{\"body\": \"/only/in/comments\"}",
            "notes.txt": "/only/in/txt",
            ".hidden.md": "/only/in/hidden",
            ".cache/x.md": "/only/in/hidden/folder",
            "shots/readme.MD": "/only/in/upper/case/extension",
        ])
        fixture.feature("beta", title: "Beta", started: "2026-03-01", files: ["decisions.md": "Also `/shared`, and /alpha/one/more."])
        fixture.put("features/loose.md", "/shared", in: fixture.docs)
        fixture.put("features/.git/feature.md", "/shared", in: fixture.docs)
        let mentions = ProjectTreeMentions.load(docs: fixture.docs)

        func ids(_ path: String) -> [String] { mentions.features(mentioning: path).map(\.id) }
        XCTAssertEqual(ids("/shared"), ["beta", "alpha"], "newest first, as the Features list")
        XCTAssertEqual(ids("/alpha/one"), ["alpha"])
        XCTAssertEqual(ids("/deep/page"), ["alpha"])
        XCTAssertEqual(mentions.features(mentioning: "/deep/page").first?.title, "Alpha")
        for path in ["/only/in/comments", "/only/in/txt", "/only/in/hidden", "/only/in/hidden/folder", "/only/in/upper/case/extension", "/", ""] {
            XCTAssertEqual(ids(path), [], path)
        }
        // The title line itself is docs text.
        XCTAssertEqual(ProjectTreeMentions(features: [(ProjectTreeFeature(id: "x", title: "X"), "# /x\n")]).features(mentioning: "/x").map(\.id), ["x"])
    }

    func testAFeatureFolderWithNoDocsMentionsNothing() {
        let fixture = TreeFixture(self)
        try? FileManager.default.createDirectory(at: fixture.docs.appendingPathComponent("features/empty"), withIntermediateDirectories: true)
        let mentions = ProjectTreeMentions.load(docs: fixture.docs)
        XCTAssertEqual(mentions.features(mentioning: "/sites"), [])
        XCTAssertEqual(ProjectTreeMentions.load(docs: fixture.root.appendingPathComponent("nowhere")).features(mentioning: "/sites"), [])
    }
}
