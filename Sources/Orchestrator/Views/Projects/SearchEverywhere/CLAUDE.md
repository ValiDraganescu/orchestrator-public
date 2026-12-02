# Search Everywhere (⇧⇧)

JetBrains-style search over the picked checkout's file names and text. Engine in Core (`Sources/OrchestratorCore/FileSearch/`), UI here.

- **Opening.** Press Shift twice (`DoubleShiftDetector`: two press-and-release taps, no other key, click or modifier in between), use the toolbar magnifier, or View ▸ Search Everywhere. It works on the Projects tab only and toggles `ProjectWorkspaceUI.searchOpen` for the current project (`AppState.toggleSearchEverywhere`).
  - `SearchEverywhereHost` is mounted once as an overlay on `ContentView.sidebarTabs`. `WindowEventMonitor` is an `NSEvent` local monitor scoped to the view's window and skipped while a sheet is attached, so it sees keys before a focused terminal does.
  - While the popup shows, a second monitor takes ↑↓ / PgUp / PgDn, ↵, ⇥ and Esc. The text field only edits the query.
  - The query field is AppKit (`SearchQueryField`): it makes itself first responder when it lands in the window and on every reopen (`selectQueryTick`), and selects only its own text. SwiftUI's `@FocusState` couldn't take focus from the file viewer's editor, and a `selectAll` sent down the responder chain then selected the open file, so typing replaced it.
- **Scope.** The checkout picked in the worktree picker, with one `SearchEverywhereModel` per checkout (`ProjectWorkspaceUI.search(for:)`). Reopening brings the last query back selected.
- **Index** (`FileIndex`). In a repo it's `git ls-files --cached --others --exclude-standard`, minus files deleted from disk; "Ignored files" adds `--others --ignored`. Outside a repo it's a walk that skips hidden folders and `node_modules` / `.build` and the like. It is re-listed every time the popup opens, and the previous list serves until the new one arrives. Capped at 100k files.
- **Names** (`NameMatcher`, `FileSearch.names`). Always case-insensitive.
  - Scores in tiers: exact › prefix › substring › camel humps (`gcm` → GitChangesModel) › wildcard. `*` matches any run, `?` one character, and a space counts as `*`.
  - A query containing `/` matches the whole relative path.
  - **Extensions are not searched** (`NameMatcher.searchable`): the name is matched without its extension, so `md` doesn't find every Markdown file. A query containing `.` (`Package.swift`, `*.scm`) matches the full name. Dotfiles keep their whole name.
  - Within a tier, recently opened files rank first (`FileTreeModel.recentFiles`), then shorter paths.
  - The top 60 are shown.
- **Text** (`ContentPattern`, `ContentSearch`, `FileSearch.content`). Matching is byte-level, one hit per line, and `*` never crosses a line. Smart case: a query with an upper-case letter is case-sensitive.
  - Skipped: binary files (a NUL in the first 8 KB) and files over 2 MB. At most 100 hits per file and 300 files.
  - Runs in parallel chunks of 64 files after a 60 ms pause. Results stream in, and the next keystroke cancels the search (`CancelToken`).
  - Columns are in UTF-16 units, so the editor can select the match.
- **Type filter.** The header's "All types" menu lists the checkout's extensions by file count (`FileIndex.typeCounts`, with "No extension" for files like `Makefile`). Picking types narrows names, text and recent files (`FileIndex.filtered(types:)`, applied before searching so the caps don't hide results). It's multi-select, × clears it, and it's kept across queries for that checkout (in memory).
- **No content index.** The file *list* is the index. Text is read from disk on every search (memory-mapped, scanned in parallel). Measured in a release build: 1,152 files / 10 MB in 13–18 ms; a 5,101-file repo in 65–120 ms. Cost grows with the bytes scanned, so a trigram index is the next step if big repos get slow.
- **Rows** (`SearchRow`). Two sections:
  - **Name matches**: one row per file, with its text hits folded under a chevron.
  - **Text matches**: files whose only match is in their text, most hits first, showing their first 3 lines and then "N more lines".
  - The All / Files / Text tabs (⇥) filter the sections. With an empty query the popup shows recent files and recent searches.
- **Opening a result** (`SearchEverywhereOverlay.activate`). The file opens in the viewer and the sidebar switches to Files ▸ Tree. `FileTreeModel.reveal(_:jump:)` expands the parents, selects the file and scrolls the tree to it (`revealTarget`).
  - The `EditorJump` selects the match, centres it, flashes it (`showFindIndicator`) and focuses `CodeEditor`. Markdown switches to Edit for a line hit.
  - A jump older than 5 s is ignored, so an editor rebuilt later doesn't replay it.
  - Closing without opening anything gives the keyboard back to whatever had it before (`FocusMemory`).

Tests: `FileSearchTests` (match tiers, extensions out of reach, type filter, humps, wildcards, path queries, ranking, smart case, line-bounded wildcards, UTF-16 columns, binary skip, `.gitignore` in a real repo, streaming and cancel).
