# Launcher

A panel over everything, opened by a system-wide hotkey (⌘Space; the Lab: ⌃⌥Space), in place of Spotlight or Raycast. It opens apps and files, calculates, and arranges the front window. A feature without a tab (`AppFeature.launcher`), set up in Settings ▸ Launcher.

## Pieces

| Piece | Where | What it does |
|---|---|---|
| `LauncherController` | here | registers the hotkeys, shows and hides the panel, handles its keys, runs a row |
| `LauncherModel` | here | the typed text → sections of rows; the selection |
| `LauncherView`, `LauncherField` | here | the panel's content; the AppKit text field |
| `LauncherSettings`, `HotkeyRecorder` | `Views/Settings/LauncherSettings.swift` | the hotkey of the launcher and of each window layout, the Accessibility status |
| `LauncherApps` | `OrchestratorCore/Launcher` | the apps, from a scan of the Applications folders |
| `LauncherFileIndex` | same | every file name under the home folder, in memory |
| `LauncherCalculator` | same | our own expression parser |
| `LauncherMatch`, `LauncherUsage` | same | the score of a name for the typed text; how often a row was picked |
| `WindowCommand`, `WindowLayout` | same | the layouts (Raycast's names) and the frame each one gives, pure |
| `WindowMover` | same | moves another app's window through Accessibility |
| `LoginItem` | same | Orchestrator as a login item (`SMAppService.mainApp`), read and set off main |
| `LauncherHotkeys` | same | the stored hotkeys by id (`launcher`, `window.<command>`) |

## Rules

- **The panel never activates Orchestrator.** `.nonactivatingPanel` with `canBecomeKey`: it takes the keyboard while the app in front stays in front, so a window layout lands on that app's window. It closes when it loses the keyboard.
- **Keys come from one local monitor** in `LauncherController` (↑ ↓, ⌃N ⌃P, ↩, ⌘↩, esc). The field only edits the text.
- **Nothing slow on main.** Apps, layouts and the calculator answer from memory in `recompute()`. Files come from `LauncherFileIndex.search` on its own queue, 140 ms after the last key. Window moves run on `WindowMover`'s queue with a one second limit per call.
- **Files are our own index, not Spotlight.** On the Mac this was written on, Spotlight held nothing of the home folder, and a launcher that depends on it finds nothing. The walk (`readdir`, about 12 to 30 s for 1.2 million entries, utility priority) starts 6 s after launch and runs again when the launcher opens and the index is older than 20 minutes. Names are one byte buffer plus offsets, searched with `memmem`; only the best 300 are `stat`ed for their date. Left out: hidden entries, `~/Library` (iCloud Drive is put back), `node_modules` and its like, `~/go/pkg`, and the inside of packages. A file made since the last walk is not found until the next one.
- **Never ask Accessibility about our own process.** It answers on the asking thread, and AppKit traps off main (this crashed the Lab). `WindowMover.run` refuses our pid; `LauncherController.moveOwnWindow` moves our windows as `NSWindow`s on main.
- **Coordinates.** `WindowLayout` works in the Accessibility space (origin top left of the main display, y down). `WindowMover.screens()` converts `NSScreen.visibleFrame`; `moveOwnWindow` flips back.
- **The calculator is ours** because `NSExpression` raises an Objective-C exception on text it can't parse. A plain number or word is not a calculation (needs an operator or a function).
- **Hotkeys.** `GlobalHotkey` ids: 30 the launcher, 100 + the command's index for layouts. They are registered in the Lab too (`allowInLab`), which is why the Lab's default is ⌃⌥Space. The feature switched off unregisters them all, so the keys go back to other apps. While Settings records a hotkey they are all off (`setRecording`).
- **A window that won't get that small** (its minimum is wider than the layout) is pulled back inside the screen after the move (`WindowLayout.pulledInside`): Right Half on a 900pt-minimum window ends against the right edge, not over it.
- **Left Half / Right Half again** give two thirds, then one third (`WindowLayout.target`). Restore goes back to the frame before the first of a row of layouts.

- **Open at login.** The launcher exists only while the app runs, so `LauncherController.askToOpenAtLogin` asks once (`launcherLoginAsked`), 4 s after the first launch with the feature on; the switch is in Settings ▸ Launcher. Never asked in the Lab, where the switch is disabled: only the installed app is a login item.

## Trying it in the Lab

`make lab`, then ⌃⌥Space. Without the keyboard (an agent, while the user works): a distributed notification `com.orchestrator.launcher.lab` with userInfo `do` = `show` (doesn't take the keyboard) | `hide` | `query` | `move` | `activate` | `window`, and `value` (the text; for `window` a `WindowCommand` raw value, with `pid`). Lab only. Each window move is logged as `Launcher: <command> on pid <n>: <outcome>`.

## Not done

- The index is not kept live (no FSEvents), and it is not saved between launches.
- No unit conversions or currencies in the calculator, no clipboard history, no snippets.
- Layouts have no gap setting, and no default hotkeys.
