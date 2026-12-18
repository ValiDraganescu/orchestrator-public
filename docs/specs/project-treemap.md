# Project treemap — spec

Settled by the wayfinder map "Wayfinder map: Project treemap" (Factory task T1) on
2026-09-13. Decisions: grilling (T2), IDEA research (T3), scan research (T4, branch
`research/treemap-scan` @ 9a2dd8d), rendering prototype (T5, `prototypes/treemap-prototype/`,
`make treemap-proto`). Glossary: CONTEXT.md → Project treemap, Line count, Treemap file
universe, Treemap exclusion list.

## What it is

A **Treemap** toggle in the Projects tab content pane that replaces the terminal pane with a
webpack-bundle-analyzer-style nested treemap of the selected project's folders and files.
Area = raw newline count (Line count). Rendered natively in Swift (SwiftUI `Canvas`).
No bundled JS, no WKWebView.

## Universe and exclusions

- **Universe**: git repository → `git ls-files -z --cached --others --exclude-standard`
  (tracked + untracked non-ignored). Not a git repository → recursive disk walk of regular
  files. Symlinks are not followed.
- **Binary** = NUL byte in the first 8 KB → line count 0, not drawn. Unreadable files are
  skipped.
- **Exclusion list**: gitignore-style patterns, one per line, `#` comments, blank lines
  ignored, markdown headings / fenced code blocks are documentation (same parser shape as
  `DictationVocabulary.parse`). Two files, **unioned** (a project pattern adds to the
  global set; there is no negation in v1, so "project wins" reduces to union):
  - Global: `<App Support>/treemap-exclusions.md` (namespace-aware, next to `state.json`),
    seeded once with a commented template containing `node_modules`, `.*`, `dist`, `build`,
    `.build`. Never overwritten.
  - Per project: `<projectRoot>/.orchestrator/treemap-exclusions.md`, created from a
    commented empty template the first time "Edit Project Exclusions…" is chosen.
  - Both re-read on every refresh (mtime-keyed parse cache like `DictationVocabulary`).
- **Matcher** (`TreemapExclusions` in `OrchestratorCore/Treemap/`): dedicated ~60-line
  gitignore(5)-semantics matcher on UTF-8 bytes, precompiled per pattern list. Rules:
  bare name (no `/`) matches any path component at any depth; `*` / `?` never cross `/`;
  a pattern containing `/` is anchored at the project root and matched segment-wise;
  leading `**/` = any depth, trailing `/**` = whole subtree, `a/**/b` = zero or more
  directories; trailing `/` = directories only; a match on a directory component excludes
  the subtree; case-sensitive. NOT supported in v1: `!` negation, `[a-z]` ranges,
  `\` escapes. Do NOT reuse `FactoryFeatures.matches` (substring semantics) or `fnmatch`
  (no `**`). The probe table in `scripts/research/treemap-scan/match.swift` on branch
  `research/treemap-scan` (commit 9a2dd8d) is the unit-test fixture: `dist` must NOT match
  `src/redistribute.ts`, `build` must NOT match `buildkit/x.go` or `foo.build.js`, `.*` MUST
  match `.git/config` and `src/.hidden/a.swift`, `node_modules` MUST match
  `packages/a/node_modules/b/x.js`, `**/*.min.js` and `vendor/**` behave per gitignore(5).

## Scanner and cache

- `TreemapScanner` (`OrchestratorCore/Treemap/`): per file `open` / `fstat` / `read(2)`
  into a reused 1 MiB buffer / `close`; NUL sniff folded into the first read; records
  `(lines, bytes, mtimeNs, size, isBinary)`. Concurrency width **4** (never core count —
  APFS collapses above ~4). Runs off-main (`Task.detached`), never from a view body.
- **Cache**: in-memory per project, keyed by relative path with `(mtimeNs, size)` as the
  validity key. A refresh re-lists the universe, stats every path, and re-reads only the
  entries whose key changed. No on-disk cache.
- Output: `TreemapNode` tree — name, relative path, isDir, lines, bytes, fileCount,
  children sorted by lines desc, top-level-ancestor index for the hue. Folders aggregate
  their children. Zero-line nodes are kept in the model but skipped by the layout.
- Budget: any realistic universe (≤ 3k files) rescans in ≤ 40 ms; a first scan of a
  100k-file tree completes in ~1 s.

## Layout and rendering (prototype variant C)

- Squarified layout (Bruls et al.), weights = line count, children sorted by lines desc,
  zero-line nodes skipped. Pure function in `OrchestratorCore/Treemap/TreemapLayout.swift`
  with unit tests (areas proportional to lines, tiles inside parent, no overlap).
- Depth: only two levels below the zoom root are drawn (children + grandchildren). Click a
  folder → it becomes the zoom root. Deep single-child chains are not collapsed.
- Geometry: padding 8pt; folder title band 24pt on depth-1 folders; tile inset 2pt;
  corner radius 6pt; 1pt stroke at 12% black.
- Labels: name (semibold 13pt at depth 1, 12pt deeper) + subtitle
  `"<lines> lines · <files> files"` for folders / `"<lines> lines"` for files, 2pt smaller,
  55% black. Subtitle only when it fits beside the title; title only when it fits; nothing
  drawn in a tile under 24×12pt. Numbers ≥ 1000 as `1.2k`; bytes as `B` / `KB` / `MB`.
- Colour: one hue per top-level folder (hue = index / count, saturation 0.35, brightness
  0.88 − 0.07·depth for folders; saturation 0.18 / brightness 0.97 for files). Root-level
  files and the root itself are gray.
- Hover: tooltip with name, relative path, `lines · bytes · files` (files omitted for a
  file). Hit test = deepest tile containing the point (tiles in preorder → last hit).
- Breadcrumb above the canvas: project name › folder › … ; clicking a crumb zooms to it.
  Escape zooms out one level; at the root Escape does nothing (it never closes the treemap).
- Header row of the pane: breadcrumb, a Refresh button (⌘R while the treemap has focus),
  an "Exclusions" menu (Edit Global Exclusions…, Edit Project Exclusions… — each opens the
  file in the default editor via `NSWorkspace`, creating it from the template first), and a
  scan status ("Scanning…" spinner during a rescan, "n files · m lines" when idle).
- Reference implementation to port, not copy verbatim: `prototypes/treemap-prototype/Sources/`
  (`Model.swift`, `Layout.swift`, `Colors.swift`, `VariantC.swift`).

## Placement and lifecycle

- Toggle: a "Treemap" button (icon `rectangle.3.group`, shortcut ⌥⌘T) in the Projects
  content pane's detail header — the `TerminalDetail` toolbar's trailing edge and, for a
  project with no terminal selected, the empty-project view. State: `AppState.treemapVisible`
  (Bool, not persisted, app-wide). When on, `ProjectContentPane.content` renders
  `ProjectTreemapPane(root:)` instead of the live content (terminal / runs); project pages
  (then selected in the sidebar; now tool windows in the ribbon, beside the treemap) still route to their detail views and turn the treemap off.
- Follows the sidebar's selected project: switching project shows that project's treemap
  (cached tree instantly if any, rescan starts at once).
- Every time the pane appears for a project a rescan starts; the previous tree stays on
  screen until the new one lands (no flash). First open shows "Scanning…" in the canvas.
- The file-tree sidebar and the treemap are independent: zooming does not change the tree
  selection; in Files mode an open file (`FileViewer`) takes the content pane ahead of the
  treemap; back in Workspace mode the treemap shows again.
- Empty state (universe empty after exclusions, or every file binary): centred text
  "Nothing to draw — every file in <project name> is excluded or binary." with an
  "Edit Exclusions…" button. Unreadable root: "Can't read <path>."
- State per project (zoom root, tree, cache) lives in a `ProjectTreemapModel`
  (`ObservableObject`) held by a `TreemapStore` keyed by `RootProject.id` on `AppState`,
  so switching projects and toggling the pane never loses the cache.

## Interaction with files and folders

- Click a file → open in the running IntelliJ IDEA window that owns it
  (`IntelliJOpener` in `OrchestratorCore`): 1) REST: probe `GET /api/about` on
  `127.0.0.1:63342…63361`, pick `productName == "IDEA"`, then
  `GET /api/file?file=<abs path>&line=1&column=1&focused=true` with header
  `Origin: http://localhost` (without it IDEA shows a trust dialog on every call).
  2) Fallback: Toolbox launcher `~/Library/Application Support/JetBrains/Toolbox/scripts/idea --line 1 <file>`
  if it exists. 3) Last resort: `OpenInEditors.open(path:with:)` for the installed IDEA
  entry. None available → toast "IntelliJ IDEA is not running" (the pane's `ActionToast`).
  Probing runs off-main; a 200 from REST ends the chain. Other editors are out of scope.
- Right-click a folder tile → context menu: **Open Terminal Here**
  (`store.addChild(ofRoot:)` then set the session cwd — a new plain terminal whose shell
  starts in that folder), **New Claude Here** (`store.addClaudeChild(ofRoot:initialCwd:)`),
  **Reveal in Finder** (`OpenInEditors.openInFinder`). Right-click a file tile → Reveal in
  Finder, Copy Relative Path.

## File layout (CLAUDE.md rules)

- Engine (pure, tested, no AppKit): `Sources/OrchestratorCore/Treemap/`
  `TreemapExclusions.swift`, `TreemapScanner.swift`, `TreemapNode.swift`,
  `TreemapLayout.swift`, `TreemapColors.swift`, `IntelliJOpener.swift`.
- Views: `Sources/Orchestrator/Views/Projects/Treemap/` `ProjectTreemapPane.swift`
  (header + canvas + empty/loading states), `TreemapCanvas.swift` (Canvas drawing + hit
  testing + hover), `TreemapBreadcrumb.swift`, `TreemapContextMenu.swift`,
  `ProjectTreemapModel.swift` (+ `TreemapStore`). One concern per file, ≤ ~1000 lines,
  sheets hoisted, nothing spawned from a view body.
- Tests: `Tests/OrchestratorCoreTests/Treemap*Tests.swift` — matcher probe table, scanner
  on a temp dir (line counts, binary detection, cache reuse by (mtime, size)), layout
  invariants, colour determinism, exclusion-file parsing + union.

## Out of scope (v1)

"Show binaries" toggle, bytes or git-churn as area metric, folder inspector pane, live
FSEvents refresh, editors other than IntelliJ IDEA, manifest-aware package semantics.
