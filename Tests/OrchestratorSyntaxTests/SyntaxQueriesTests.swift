import Foundation
import SwiftTreeSitter
import XCTest
@testable import OrchestratorSyntax

/// Every bundled query must compile against its pinned grammar and color a
/// real snippet: a grammar bump that renames a node fails here, not as a
/// silently grey file viewer.
final class SyntaxQueriesTests: XCTestCase {
    private let samples: [SyntaxLanguage: String] = [
        .bash: "for f in *.txt; do echo \"$f\"; done\n",
        .css: ".btn:hover { color: #fff; margin: 4px; }\n",
        .dockerfile: "FROM node:20 AS build\nRUN pnpm install\n",
        .go: "package main\nfunc main() { fmt.Println(\"x\") }\n",
        .html: "<div class=\"a\"><p>Hi</p></div>\n",
        .javascript: "const el = <A b=\"c\" />;\nfunction f(a) { return a ?? 1; }\n",
        .json: "{\"a\": [1, true, null]}\n",
        .markdown: "# Title\n\n```ts\nconst a = 1;\n```\n",
        .markdownInline: "some *em* and `code`",
        .python: "def run(n: int) -> str:\n    return f\"{n}\"\n",
        .rust: "fn main() { let v = vec![1]; println!(\"{}\", v.len()); }\n",
        .sql: "SELECT id, name FROM users WHERE created_at > now() - interval '1 day' ORDER BY id;\n",
        .swift: "struct Row: View { var body: some View { Text(\"x\") } }\n",
        .toml: "[tool]\nname = \"a\"\n",
        .tsx: "const el = <Button onClick={() => go(1)} />;\n",
        .typescript: "export async function load(p: string): Promise<void> {}\n",
        .yaml: "key: value\nlist:\n  - 1\n",
    ]

    func testEveryLanguageHighlights() throws {
        for language in SyntaxLanguage.allCases {
            let config = try SyntaxQueries.configuration(for: language)
            let text = try XCTUnwrap(samples[language], "no sample for \(language)")
            let parser = Parser()
            try parser.setLanguage(config.language)
            let tree = try XCTUnwrap(parser.parse(text))
            let query = try XCTUnwrap(config.queries[.highlights])
            let highlights = query.execute(in: tree).resolve(with: .init(string: text)).highlights()
            XCTAssertFalse(highlights.isEmpty, "\(language) produced no highlights")
            XCTAssertTrue(highlights.contains { SyntaxTheme.color(for: $0.name) != nil }, "\(language): no capture has a theme color")
        }
    }

    func testTypeScriptGetsKeywordsTypesAndFunctions() throws {
        let text = "export async function load(path: string): Promise<Config> { return JSON.parse(path) }"
        let config = try SyntaxQueries.configuration(for: .typescript)
        let parser = Parser()
        try parser.setLanguage(config.language)
        let tree = try XCTUnwrap(parser.parse(text))
        let names = Dictionary(
            config.queries[.highlights]!.execute(in: tree).resolve(with: .init(string: text)).highlights()
                .map { ((text as NSString).substring(with: $0.range), $0.name) },
            uniquingKeysWith: { _, last in last })
        XCTAssertEqual(names["function"], "keyword")
        XCTAssertEqual(names["load"], "function")
        XCTAssertEqual(names["string"], "type.builtin")
        XCTAssertEqual(names["Promise"], "type")
        XCTAssertEqual(names["parse"], "function.method")
    }

    func testDetection() {
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/b.tsx"), .tsx)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/vite.config.mts"), .typescript)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/Dockerfile"), .dockerfile)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/Dockerfile.dev"), .dockerfile)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/pnpm-lock.yaml"), .yaml)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/.zshrc"), .bash)
        XCTAssertEqual(SyntaxLanguage.detect(path: "/a/drizzle/0042_booking_slots.sql"), .sql)
        XCTAssertNil(SyntaxLanguage.detect(path: "/a/notes.txt"))
        XCTAssertEqual(SyntaxLanguage.named("ts"), .typescript)
        XCTAssertEqual(SyntaxLanguage.named("markdown_inline"), .markdownInline)
        XCTAssertEqual(SyntaxLanguage.named("shell"), .bash)
    }

    func testThemeFallsBackToTheParentCapture() {
        XCTAssertEqual(SyntaxTheme.color(for: "function.method.call"), SyntaxTheme.color(for: "function"))
        XCTAssertEqual(SyntaxTheme.color(for: "keyword.return"), SyntaxTheme.color(for: "keyword"))
        XCTAssertNil(SyntaxTheme.color(for: "none"))
    }
}
