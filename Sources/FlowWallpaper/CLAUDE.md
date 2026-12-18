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
| `main.swift` | the command line modes (`--snapshot`, `--film`, `--record`, `--stream`, `--bench`, `--fishcheck`) and the run loop |
| `WallpaperWindow.swift` | the desktop window of one screen and its frame pacing |
| `WallpaperApp.swift` | the app delegate: windows, pausing, what other windows cover, films, the desktop stills |
| `WallpaperCommands.swift` | commands in, state out |
| `Renderer.swift`, `Shaders.swift`, `SceneShaders.swift`, `NebulaShader.swift`, `QuasarShader.swift` | the particle wallpapers |
| `Lenia.swift`, `LeniaSpecies.swift` | Lenia |
| `Aquarium.swift` | Reef Aquarium |
| `Seabed.swift`, `Fish.swift`, `Film.swift`, `Record.swift` | Sea Floor, its fish, and its film |
| `Stream.swift` | Sea Floor live for a camera background (`--stream`) |
| `Predator.swift` | Sea Floor's hunter: the barracuda's mind (`Hunt`) and the other fishes' fright |
| `Crabs.swift` | Sea Floor's crabs: where they walk, what they climb, when they feed |
| `SeaHorses.swift` | Sea Floor's sea horses: holding on to the kelp, swimming to another stand |
| `Others.swift` | how the crabs and sea horses are moved on and drawn with the fish, and without them |
| `SeabedAmounts.swift` | Sea Floor's amounts as numbers of the user's own: rocks, corals, plants, schools, crabs, sea horses |
| `FishCheck.swift` | aids for trying the fish: `--fishcheck` and the row of specimens (`FLOW_FISH_SHOW`) |
| `Assets/` | pictures, meshes and the Python scripts that made them (`Assets/README.txt`: sources and licences, all CC0) |

The copied files are larger than this repo's 1000-line habit (`Seabed.swift` is about 2900 lines, mostly shader source). They were brought over as they were.

## Trying it

- A still without touching the desktop: `FlowWallpaper --snapshot out.png --scene 9 --width 640 --height 400 --play 3 --time 40` (the tab's thumbnails are made this way).
- Environment switches kept from the standalone: `FLOW_DEBUG` (frame timing on stderr, which the app writes to `<home>/helper.log`), `FLOW_COVERLOG`, `FLOW_FILMLOG`, `FLOW_FILM=0`.
- The screen saver of the standalone (`Saver/`) was not brought over.

## Sea Floor: live in a call (`--stream`)

`FlowWallpaper --stream --width 1280 --height 720 --fps 30 --megabits 4` draws the Sea Floor as it happens, encodes each frame (VideoToolbox H.264, no frame reordering, a key frame every 2 s) and writes it to stdout as a browser native message. The browser extension's native host starts it with the host's own stdout (`Sources/orc/NativeHostWallpaper.swift`), and the extension's Vanish Cam draws it behind the user on Google Meet (`extension/src/vanish/CLAUDE.md`, Sea Floor background).

- **A process of its own**, like `--film`: its own `Renderer` and its own shoal. It reads the wallpaper's settings (`FLOW_SUITE`), so it is the user's scene, but the fish are not where the desktop's are. Its hour and weather are the wallpaper's unless the native host sets `FLOW_HOUR` / `FLOW_WEATHER` (the asker's `hour` / `weather`): Vanish Cam always asks for midday (120) and clear (0). It runs whether the wallpaper is on, paused, covered or playing its film.
- **The weather is read, never fetched**: `weatherLast` from the settings, once a minute (the wallpaper keeps it current). A change to the scene made in the tab reaches a stream only when it is started again.
- **stdout carries frames only.** The mode keeps the real stdout for itself and points fd 1 at stderr, so a stray `print` cannot break the browser's framing.
- **It ends** when its parent does, or when a write to stdout fails (the browser closed the port).
- **The bait**: a line `lure U V` on stdin (a point of the picture, 0 ... 1 across and down) sets `SeabedShoal.lure` on the eye's line of sight through that point, 0.7 m off where the water is open there (else farther). While it is set every free, unfrightened tetra makes for it (`step` in `Fish.swift`: its pull, a higher wanted speed, kicks more often) and, once within 10 cm, minds its neighbours again, so they mill about it. `lure off`, or a second without a line, ends it and they go back to their shoals. The reef fish and the hunter are not drawn to it. The desktop wallpaper never sets it.
- Trying it: `FLOW_STREAMLOG=1` prints frames a second, Mbit/s and the time to draw a frame on stderr every 5 s.

## Sea Floor: the hunter

One great barracuda (`Predator.swift`; the Predator switch, `seabedPredator`, on by default). It is the last entry of `SeabedShoal.reef`, so `step` moves it like any reef fish (round rocks, off the floor); `Hunt` adds its mind: at peace → stalking → striking → swallowing or a miss. The header of `Predator.swift` has the rules and the numbers.

- **Its model** is `Assets/reef8.mesh`, made by `make_reef.py`. Its kind inside the mesh is 9, not 8: 8 is the fishing tackle's, and the shaders tell the two apart by it (`sbReefPaint`, `sbFishVertex`).
- **A fish that is eaten** is hidden the way a hooked fish is (`caught = 4`) and comes back in from beside the picture after 40 to 90 s (`Hunt.eaten`). The fish count never changes.
- **Fright** is one number on each fish (`Fish.fear`), set while the hunter strikes and gone in under two seconds. A tetra makes a fast start; a reef fish hurries off; a clownfish goes down into its anemone.
- **Its jaws** open wide as it strikes (the shader reads that from how hard its tail beats: see breathing, below).
- **Played as a film**, the Sea Floor is one recorded minute on a loop: it shows whatever the hunter did in that minute, every minute.
- **Checking a change to it without the desktop**: knowledge document `sea-floor-fish-checks`.

## Sea Floor: turning

A fish's head leads its turn and the body follows (`Fish.bend`: how far the tail's heading is behind the head's). `Fish.swift` sets how far by kind (a tetra flicks; a reef fish up to about 45°; the barracuda up to 90°, more the faster it turns); the shader's `sbFishArc` lays the body along a circular arc by it, and `SeabedShoal.swing` repeats that arc for the checks against rock.

## Sea Floor: crabs

Crabs (`Crabs.swift`; the Crabs menu or a number, `seabedCrabs`, eight by default), also when Fish is None.

- **What they stand on** is `SeabedScene.top`: the highest rock at a place, or the sand. So a rock is climbed, never passed through. It is read on a 2 cm grid, each square worked out the first time a crab comes near (a rock's triangles are searched for it: too slow to do for the whole floor at once).
- **Plants** do not stop them. **Corals**: they go round the solid ones (domes, soft animals) and walk in under the branching ones. A scene can hold thousands of corals, many on the rocks; going round every one left the crabs boxed in and never on a rock.
- **Feeding**: at a plant or on a rock a crab stops and its claws go to the mouth in turn. Nothing is taken from the plant or the rock's growth: only the crab moves.
- **Drawing**: `Assets/crab0.mesh` (`make_crab.py`, kind 10) through the fishes' pipeline, after the tackle. `sbCrabMove` steps the legs and moves the claws; `sbReefPaint` paints it. In its SbRock the fish's `bend` slot holds the way it walks, from straight ahead.
- **Checking**: `--fishcheck` prints a `crabs:` line; `FLOW_FISH_SHOW` with `FLOW_FISH_ONLY=10` shows one alone; `FLOW_CRABLOG=1` prints where each is, every frame (knowledge document `sea-floor-fish-checks`).

## Sea Floor: sea horses

Sea horses (`SeaHorses.swift`; the Sea Horses menu or a number, `seabedHorses`, six by default), also when Fish is None. A scene without kelp has none.

- **Holding on**: each winds its tail round a kelp's stipe and stands upright beside it. Where the stipe is at the drawn moment is worked out on the CPU exactly as `sbPlantVertex` sways it (`stem`), from the stipes' middle lines in `Assets/plant7.stipes` (written by `make_plants.py` with the kelp). **Change the kelp's sway in the shader and `stem` must change with it**, or the tails leave the stipes.
- **The tail** hangs straight in the model; `sbHorseTail` walks its middle line in twenty steps, curled up (free) or reaching to the side and wound in a helix (holding). `SeabedHorses.wound` walks the same line to know where the stipe must pass: the numbers are in both.
- **Moving on**: after 30 to 90 s a sea horse lets go, swims upright to a stipe in another stand along a way laid out beforehand (`plan`: straight seen from above, arched just high enough to be clear of rock and coral), and takes hold, turning side on to the eye on the eye's side of the stipe. Half of them are mirrored (`hand`), so some face left and some right.
- **Kelp before a sea horse** would hide it nearly always. `SbScene.parted` gives `sbPlantVertex` the twelve nearest sea horses, and kelp before one is moved back along the eye's line of sight to just behind it: it looks the same and the sea horse is in front. The trick only holds for the one eye: anything that draws the plants from another point (there is nothing today) would show it.
- **Colours**: the first is painted as the user's picture (`sbReefPaint`, kind 11); the others are that turned a little round the colour wheel by their seed (a quarter of a turn at most, so all stay pink, orange and yellow). They are **brighter than the light on them** on purpose (the user's wish: as bright as the picture): `sbFishFragment` adds their own colours, made stronger, at the level of the water's light, and puts back most of what the water between takes from them. Don't "correct" that to the fishes' lighting.
- **Drawing**: `Assets/seahorse0.mesh` (`make_seahorse.py`, about 67,000 triangles) through the fishes' pipeline, after the crabs. In its SbRock, `r2.w` is the winding's radius in thousandths of its height plus, after the point, how far it is wound.
- **Checking**: `--fishcheck` prints a `sea horses:` line; `FLOW_FISH_SHOW` with `FLOW_FISH_ONLY=11` shows one alone; `FLOW_HORSELOG=1` prints where each is, every frame (knowledge document `sea-floor-fish-checks`).

## Sea Floor: amounts as numbers

Beside each menu of amounts (A Few, Some, Many) the tab has a field for a number of the user's own (`SeabedAmounts.swift`): rocks, corals, plants, schools of fish, crabs, sea horses.

- **Rocks, corals, plants**: `SeabedScene.exactly` looks for the least menu amount that scatters that many and leaves the surplus out, so a number is laid out the way the menus lay things out. The number is kept as `seabedRockCount` / `seabedCoralCount` / `seabedPlantCount`; choosing from the menu forgets it. Every place that lays a scene out asks `rocksWanted` / `coralsWanted` / `plantsWanted`, never the scatter functions. A large number of corals takes some seconds (many trial scatters), on the helper's main thread.
- **Fish**: the number is schools of tetras, about 48 to a school (`seabedFish` stays a number of fish: schools x 48); the reef fish come with them as before.
- **Crabs and sea horses**: the menu and the field set the same number (the same command id).
- While a number of the user's own stands, the menu beside it shows none of its amounts chosen (its value is -1).

## Sea Floor: breathing

Every fish opens its mouth, shuts it and lifts its gill covers, over and over, harder the harder it swims. All of it is in the shaders (`Seabed.swift`), none in the meshes or in `Fish.swift`:

- `sbFishHead(kind)` has each kind's numbers (where the jaw hinges, how far it drops, how fast it breathes, how far a cover lifts); `sbGillEdge` and `sbGillSide` say where the cover's hind edge is.
- `sbFishVertex` drops the lower half of the head's rings about the hinge and pushes the cover out, and hands how open each is to the fragment shader in `growth.z` (mouth in hundredths, gills after the point).
- `sbFishFragment` paints the dark of the mouth between the jaws and the red slit behind a lifted cover.
- A new kind of fish needs a line in `sbFishHead` only if the default (a small mouth) is wrong for it.
