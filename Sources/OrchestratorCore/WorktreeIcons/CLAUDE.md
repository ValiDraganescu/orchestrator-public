# Project and worktree icons

## Worktree icons (`WorktreeIcons/`)

A linked worktree's picker swatch shows a glyph Claude drew for its name, instead of the generic branch symbol. Main checkout and "All" keep their SF Symbols.

- **`WorktreeIconService`** (main actor, `.shared`): `iconIDs` maps normalized worktree path → icon id. `WorktreePicker` (its `worktreeUpkeep`) calls `request(path:name:branch:)` from `.task` for every worktree of the project (never from `body`). An assigned icon shows at once; otherwise the request is queued. One Claude run at a time, so a second similar worktree sees the icon just drawn for the first. A failed run is not retried until relaunch.
- **`WorktreeIconDesigner`**: one `claude -p --model sonnet --tools ""` call per worktree (through `ClaudePrint`, the shared one-shot runner also used by `NoteTitler`). Claude gets the name, branch and the cache catalog (id | description | keywords) and replies with JSON: reuse a catalog id (only when it obviously depicts the name's main concept), or a new 24×24 white-stroke SVG with a description and keywords. The SVG is sanitized (no script, style, href, `url(`, image, use, event handlers) before it is stored.
- **`WorktreeIconLibrary`**: `<App Support>/worktree-icons/`:
  - `index.json`: icons (description, keywords, names, `reuseCount`, `lastUsedAt`) + path → icon assignments;
  - `icons/<id>.svg`;
  - `usage.jsonl`: one line per decision (`generated` / `reused` / `failed` / `expired`, with catalog size and duration). This is the data for deciding whether the cache is worth keeping versus generating every time: e.g. `jq -r .event usage.jsonl | sort | uniq -c`.
- **Expiry**: an icon not on screen for 30 days is deleted (file, entry, assignments) on the first request after launch. Showing a worktree bumps its icon's `lastUsedAt` (saved at most hourly).
- UI: `Views/Projects/Icons/WorktreeIconImage.swift` decodes the SVG once per id as a template `NSImage`; `ScopeSwatch(image:)` tints it white. The row tooltip names what the icon depicts.

Live check: `WORKTREE_ICON_LIVE=a,b WORKTREE_ICON_OUT=/tmp/x swift test --filter WorktreeIconDesignerTests/testLive`.

## Project icons (`ProjectIcons/ProjectIconLocator.swift`)

The project picker, its popover and the starred strip show the icon a project ships (`ProjectIconBadge`), else the letter badge. `ProjectIconCache` looks each project up once per app launch, off main.

Ranking (minus 10 per directory level, minus 300 under fixtures/tests/docs/research/art/…):
`.orchestrator/icon.*` (explicit override) › `AppIcon.appiconset` largest image › `.icns` (in `Resources/` or root) › Android `ic_launcher-playstore.png` / densest `mipmap-*/ic_launcher.png` › root `icon.png`/`logo.svg` › web manifest's largest square icon (Windows tiles and splash screens last/skipped) › entry `index.html` `<link rel="icon">` (≤ 2 levels deep, not inside `public/`/`static/`) › well-known names in web asset folders (`apple-touch-icon`, `icon-512`, `icon`, `favicon.svg/png/ico`, `logo`).

Never walked: dot-dirs, `node_modules`, `build`, `dist`, `out`, `Pods`, `DerivedData`, `*-worktrees`, Unreal output, …. Framework placeholders are skipped by name (`vite.svg`, `next.svg`, …) and by MD5 (create-next-app and Nx `favicon.ico`).

Live check against real repos: `PROJECT_ICON_SCAN=/path/a:/path/b swift test --filter ProjectIconLocatorTests/testLiveScan`.
