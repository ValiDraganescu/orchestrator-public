# Terminal find (⌘F)

Every terminal (agents, shells, runs, the Assistant's) searches its scrollback with ⌘F. The bar (`TerminalFindBar`, AppKit, its controls on the system's `NSGlassEffectView`, light or dark with the window) is a subview of the session's `TerminalHostView`, so the query and options belong to that terminal and survive switching away and back.

- **Keys.** ⌘F opens or refocuses the bar (a single-line selection becomes the query). ↩ / ↑ / ⌘G go to the older match, ⇧↩ / ↓ / ⇧⌘G to the newer one. Esc or × closes it and gives focus back to the terminal. `Aa` toggles match case (off = case-insensitive), `.*` toggles regex. Edit ▸ Find menu actions route here instead of SwiftTerm's own bar.
- **Where it lands.** Typing lands on the newest match (the bottom). A longer query keeps its match, and an option change stays on it when it still matches. The current match is the terminal selection, so ⌘C copies it.
- **Folded diffs open while the bar shows** (`Sources/OrchestratorCore/DiffFold/CLAUDE.md`), so the counter, the stepping and what's on screen agree; they fold again when it closes.
- `performKeyEquivalent` takes ⌘F/⌘G before forwarding ⌘-combos to the PTY (see the command-key forwarding note in `TerminalHostView`).

## Two engines

- **Stepping** uses SwiftTerm's `findPrevious` / `findNext`. That is the only public way to select a match and scroll to it.
- **Counting** ("12/40") does not use SwiftTerm's `searchMatchSummary`, which re-walks the buffer cell by cell on main: about 170 ms for a full 50k-line scrollback, even in release. Instead, `TerminalTextSnapshot` captures the buffer as text once per output burst, on main (about 40 ms at 50k lines). The regex scan then runs on a background queue (about 5 ms).
- Every query change counts first and only steps when there are matches, so a query with no matches never walks the buffer on main.
- The snapshot joins a row that fills the full width with the next one, as SwiftTerm's search joins wrapped rows (its `isWrapped` is internal).
- **Position.** The "12" comes from the selection's start, read by reflection (`findSelectionStart`, because SwiftTerm's `selection` is internal). If SwiftTerm renames that field, the counter shows "N matches" without a position.
- **Live output.** Every PTY burst drops the snapshot. While the bar is open, it re-counts 300 ms after output settles.

Tests: `TerminalFindTests` (headless `TerminalHostView`: newest first, stepping and wrap, case/regex, re-count on output, snapshot positions, 50k-line timing).
