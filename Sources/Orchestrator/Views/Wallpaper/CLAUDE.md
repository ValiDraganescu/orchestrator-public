# Wallpaper tab

The switch and the controls of the live wallpaper. The wallpaper itself is drawn by a helper process (`Sources/FlowWallpaper/CLAUDE.md`); nothing of it runs in the app.

## Pieces

| Piece | Where | What it does |
|---|---|---|
| `WallpaperWire` | `OrchestratorShared` | the notification names, the environment names and the Codable state both sides share |
| `WallpaperController` | `OrchestratorCore/Wallpaper` | starts and stops the helper, sends commands, publishes `phase` and `state` |
| `WallpaperImport` | same | once per settings domain: copies the standalone app's settings and saved scenes |
| `WallpaperStandalone` | same | finds the standalone app (login agent or running) and retires it |
| `WallpaperThumbnails` | same | a still per wallpaper from `FlowWallpaper --snapshot`, cached in `<home>/thumbs` |
| `WallpaperScreen` | here | header (status, Pause, the switch), the off / starting / failed / running pages, the standalone banner, the delete dialog |
| `WallpaperSectionView`, `WallpaperScenePicker` | here | a section of controls; the wallpaper picker as tiles |
| `WallpaperControlRow` | here | one control by kind: segmented or menu choice, switch, button, text field, saved scenes |

## Rules

- **The tab draws what the helper sends.** Choice lists live in the helper's `snapshot()`. Don't repeat one here. The one control the tab knows by id is `scene` (drawn as tiles).
- **Off until switched on.** `wallpaperEnabled` (UserDefaults) is the user's switch; the feature switch (Settings ▸ Features ▸ Wallpaper) stops the helper too. `WallpaperController.boot()` (from `bootOnce`) starts it again at launch when it was left on.
- **One helper per app flavour.** Settings domain and channel are `com.orchestrator.wallpaper.<namespace>`, files are `<Application Support>/<namespace>/Wallpaper`. The Lab can run its own wallpaper (it is the only place to try a change), over the daily driver's: switch it off in the Lab when done.
- **Nothing on main but the Process launch.** The import, the state file read, the thumbnails and the standalone check run detached. State arrives as a notification, then one small file read.
- **The helper's exit is the truth.** `phase` goes to `.off` or `.failed` in the termination handler, never when stop is asked. A helper that ends by itself is not restarted: the page shows the last lines of `helper.log` and Try Again.

## Trying it in the Lab

`make lab`, open the Wallpaper tab, Switch On. Buttons, switches and segmented controls answer to `AXPress`; the pop-up menus (Lenia's Kind, Time of Day) need a real click, so send their command instead: a distributed notification `com.orchestrator.wallpaper.command` with object `com.orchestrator.wallpaper.OrchestratorLab` and userInfo `id`, `value`. Read the answer in `~/Library/Application Support/OrchestratorLab/Wallpaper/state.json`.
