# FlowWallpaper: the live wallpaper helper

A separate process that draws a moving wallpaper on a desktop-level window per screen, with Metal. It was the standalone "Flow Wallpaper" app (a menu bar item); here it has no interface of its own: the Wallpaper tab of the app is its only control (`Sources/Orchestrator/Views/Wallpaper/CLAUDE.md`).

## Why a process of its own

- Its frames are driven on its main thread (`CADisplayLink` per screen). Inside the app that would be the thread keystrokes wait on.
- A shader or driver fault ends the wallpaper, not the terminals.
- It keeps the standalone's design: globals for the settings, `UserDefaults` as the store, and a child of its own (`--film`) that records the sea floor as a film.

## Where it lives and how it is started

- `make app` puts it in `Orchestrator.app/Contents/Helpers/FlowWallpaper.app` (its own bundle id `com.orchestrator.flowwallpaper`, `LSUIElement`, `Resources/FlowWallpaper-Info.plist`) and signs it before the app around it. The pictures and meshes in `Assets/` are copied into the helper's `Contents/Resources`, where `assetURL` finds them through its `Bundle.main`. SwiftPM excludes `Assets`: there is no resource bundle.
- `WallpaperController` (OrchestratorCore) starts it with three variables (`WallpaperWire`): `FLOW_SUITE` (the settings domain and the notification channel), `FLOW_HOME` (saved scenes, desktop stills, `state.json`) and `FLOW_FOLLOW_PARENT=1`. Without them it uses the standalone's names (`local.flowwallpaper`, `Application Support/FlowWallpaper`): `FlowEnvironment.swift`.
- It ends when its parent does, and on SIGTERM it terminates the AppKit way, so `applicationWillTerminate` puts the user's desktop pictures back (`main.swift`).
- Never read `UserDefaults.standard`, `Bundle.main.executableURL` or Application Support directly here: use `flowDefaults`, `flowExecutable`, `flowHome`.

## Commands and state

`WallpaperCommands.swift`. A command is a distributed notification (`WallpaperWire.commandNote`, object = the channel, userInfo `id` + `value`); `perform` does what the menu item of that name did. After every command, and when the live weather or the shuffled Lenia kind changes, `publish()` writes the whole state to `<home>/state.json` and posts `WallpaperWire.stateNote`.

The state is the list of controls for the wallpaper on screen (`snapshot()`): the helper owns the choice lists, the tab draws them. A new setting is one control in `snapshot()` and one case in `perform`; the tab needs no change unless it is a new kind of control.

## Files

| File | Holds |
|---|---|
| `main.swift` | the command line modes (`--snapshot`, `--film`, `--record`, `--bench`, `--fishcheck`) and the run loop |
| `WallpaperWindow.swift` | the desktop window of one screen and its frame pacing |
| `WallpaperApp.swift` | the app delegate: windows, pausing, what other windows cover, films, the desktop stills |
| `WallpaperCommands.swift` | commands in, state out |
| `Renderer.swift`, `Shaders.swift`, `SceneShaders.swift`, `NebulaShader.swift`, `QuasarShader.swift` | the particle wallpapers |
| `Lenia.swift`, `LeniaSpecies.swift` | Lenia |
| `Aquarium.swift` | Reef Aquarium |
| `Seabed.swift`, `Fish.swift`, `Film.swift`, `Record.swift` | Sea Floor, its fish, and its film |
| `Assets/` | pictures, meshes and the Python scripts that made them (`Assets/README.txt`: sources and licences, all CC0) |

The copied files are larger than this repo's 1000-line habit (`Seabed.swift` is about 2900 lines, mostly shader source). They were brought over as they were.

## Trying it

- A still without touching the desktop: `FlowWallpaper --snapshot out.png --scene 9 --width 640 --height 400 --play 3 --time 40` (the tab's thumbnails are made this way).
- Environment switches kept from the standalone: `FLOW_DEBUG` (frame timing on stderr, which the app writes to `<home>/helper.log`), `FLOW_COVERLOG`, `FLOW_FILMLOG`, `FLOW_FILM=0`.
- The screen saver of the standalone (`Saver/`) was not brought over.
