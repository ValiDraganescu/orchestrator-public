# Terminals fold Claude's edit diffs at display time, in a vendored SwiftTerm

**Status:** Accepted (2026-10-16).

Claude Code prints every edit's diff into the transcript. In a terminal the diffs drown out the conversation, and Claude Code has no setting to hide them (its focus view needs its fullscreen renderer, which gives up scrollback, and tells Claude you see only its final message). The file viewer shows the same changes as a proper diff (the header's Changes toggle), so the terminal folds them: the tool row and its `⎿` summary stay, with "▸ show diff (14 lines)" added; a click opens it.

## Options weighed

| Option | Why not |
|---|---|
| Filter the diff out of the PTY stream | Claude redraws its live region with relative cursor moves, counting the rows it printed. Remove rows and it overwrites the wrong ones. |
| Delete the rows from SwiftTerm's buffer | Claude also repaints the whole screen from the top-left (`CSI H` + erase per row). Rows deleted on screen come back; rows pulled down from scrollback to fill the gap get overwritten and are lost. |
| Claude Code's focus view (`viewMode: "focus"`) | Needs `/tui fullscreen` (alternate screen: no scrollback, no ⌘F), and changes how Claude reports. |
| **Fold at display time** | The buffer stays exactly what Claude wrote; the view shows a copy of its row list without the hidden rows. Chosen. |

## Decisions

- **SwiftTerm is vendored** (`Vendor/SwiftTerm`, upstream v1.14.0 `849e8a4`, `Sources/SwiftTerm` + LICENSE, DocC catalog dropped). The view reads every row through `Terminal.displayBuffer`; the patch makes that a folded copy when a row folder is set. Local changes are marked `ORCHESTRATOR PATCH`; `RowFolding.swift` is the bulk of it. (A later, unrelated patch: `Mac/ContrastFloor.swift` + `minimumContrast`, a minimum text contrast against each cell's background, set by `TerminalPalette`.)
- **Generic in SwiftTerm, Claude-specific in Core.** SwiftTerm knows only `TerminalRowFolder` (a kind per row, folds over the kinds, a label). `ClaudeDiffFolder` (Core) recognises Claude's rows.
- **Shared rows.** The folded copy holds the same `BufferLine` objects; only each summary row is copied, to carry its label. A row is classified again only when its `generation` changes.
- **Not during a parse.** The view asks for the display on every scrolled line while output is parsed; it gets the last build until the parse ends, then one rebuild.

## Consequences

- A rebuild walks every row: about 1.2 ms at 25k lines (5,000 folds) in release, on main, at most once per display update while output streams, and only in terminals that have folds.
- Updating SwiftTerm = re-copy `Sources/SwiftTerm` and re-apply every `ORCHESTRATOR PATCH`.
