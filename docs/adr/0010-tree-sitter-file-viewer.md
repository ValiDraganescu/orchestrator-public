# The file viewer highlights with tree-sitter (Neon), in its own target

**Status:** Accepted (2026-10-15).

The Projects file viewer was a plain SwiftUI `TextEditor`. It is now `CodeEditor` (`Sources/OrchestratorSyntax`): a TextKit 1 `NSTextView` with a line-number gutter, highlighted by [Neon](https://github.com/ChimeHQ/Neon) over [SwiftTreeSitter](https://github.com/ChimeHQ/SwiftTreeSitter), one tree-sitter grammar package per language.

## Options weighed

| Option | Why not |
|---|---|
| Highlightr (highlight.js in JavaScriptCore) | Regex quality, re-highlights the whole file per edit (~50–200 ms on big files), patchy upkeep. |
| Read-only web view (Shiki / highlight.js) | Loses editing, which the viewer has. |
| Hand-rolled regex highlighter | Toy quality; every language costs the same as the first. |
| **tree-sitter + Neon** | Real parse, incremental, styles only the visible range. Costs a dependency per grammar. Chosen. |

## Decisions

- **Own target.** `OrchestratorSyntax` holds every grammar and Neon, so `OrchestratorCore` (and its test build) and `orc` don't compile ~70 MB of generated `parser.c`. Only the `Orchestrator` executable depends on it.
- **Our own copy of the queries** (`Resources/syntax-queries/<language>/`). The .app doesn't ship SwiftPM resource bundles, so the grammar packages' `queries/` folders aren't reachable at runtime. The Makefile copies our folder into `Contents/Resources`. Owning the files also lets TypeScript / TSX include the JavaScript queries they build on.
- **Query order is last-wins.** Neon applies highlights sorted by start, then capture-name depth (`function.method` after `function`), then pattern index, and the later one paints over. Upstream tree-sitter queries assume first-wins, but the name-depth tiebreak already resolves nearly every overlap. Where it didn't (JSX tags vs. the generic `@variable`), the combined files put the more specific file last: JavaScript, then TypeScript, then JSX.
- **TextKit 1.** Neon's own guidance: flicker-free on-keypress styling is only achievable on TextKit 1, and a vertical `NSRulerView` gutter is straightforward there.
- **Everything is pinned to an exact version or commit** (`Package.resolved` is gitignored, so the manifest is the only lock):
  - **Neon is vendored** (`Vendor/Neon`, upstream `38cf4a6`, Sources + LICENSE unmodified). Upstream has no tag that builds against current SwiftTreeSitter, and its manifest asks for SwiftTreeSitter's `main` *branch*, which SwiftPM won't let the root pin. The vendored manifest pins SwiftTreeSitter and Rearrange to exact commits instead. Updating Neon = re-copy its `Sources/` and bump the commit in both manifests.
  - css / javascript / python / go stay below 0.25 and yaml below 0.7.1: those releases' manifests drop `scanner.c` under SwiftPM (a cwd-relative `fileExists`), so linking fails.
  - SQL comes from tree-sitter-sql's `gh-pages` branch at a fixed commit: its tags have neither a resolvable manifest nor the generated parser (40 MB of `parser.c`, too big to vendor).

## Consequences

- Highlighted: TypeScript, TSX, JavaScript (JSX), Python, Go, Rust, JSON, Bash, CSS, HTML (with `<script>`/`<style>` injections), Swift, YAML, TOML, Markdown (inline, front matter and fenced code injected), Dockerfile, SQL. Anything else shows plain.
- The grammars add roughly 25 MB to the binary and SQL's parser about 40 s to a cold release build.
- `SyntaxQueriesTests` parses a sample per language and fails if a query no longer compiles or colors nothing, so a grammar bump that renames nodes is caught.
- Bumping a grammar: change its pin in `Package.swift`, re-copy its `queries/*.scm` into `syntax-queries/` (keep the concatenation order above), run the tests.
