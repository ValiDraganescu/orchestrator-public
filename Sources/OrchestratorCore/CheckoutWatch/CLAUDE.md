# CheckoutWatch: file changes in a checkout, nothing git ignores

`CheckoutWatcher.shared` is the one watcher of a checkout's files. The file tree and the Changes list (`DirectoryEventStream`), the code index (`FileEventStream`, CodeIntel) and Security's lockfile watch (`InventoryWatcher`) subscribe to it. **Nothing git ignores is watched**: a build writing `target/`, `node_modules/`, `.build/` sends no event to the app. The file tree's Reload from Disk (a folder's right-click, or the empty space under the rows) re-lists an ignored folder instead (the user's call, 2026-12-15).

## Why

On 2026-12-15 `fseventsd` had run at 100% CPU for weeks, at 11 GB, delivering events to new streams 20 s late or not at all. The app had four streams over each checkout (tree, Changes, code index, and Security's over every checkout of every project). None of them left anything out, so every file cargo wrote into the bizbeecms worktrees' `target/` folders (30 to 95 GB each, ~90k files) went to each of them. The cause inside `fseventsd` was never proven (an agent has no root to sample it). Only a restart (`sudo killall fseventsd`, or a reboot) brings it back. Knowledge: `fsevents-calls-block-main`.

## How (`WatchPlan`, `CheckoutRootWatch`)

FSEvents watches a path recursively and takes at most 8 exclusions. A checkout has 20 to 40 ignored folders, so the plan avoids registering them at all:
- `WatchPlan.make(root:)`: one `git ls-files --others --ignored --exclude-standard --directory -z` (~0.2 s on bizbeecms; git doesn't descend into ignored folders), plus `.git`. A folder that holds a tracked file is never listed whole, only its untracked ignored files.
- **Spine folders**: the root and every folder above an ignored folder. Each gets a kqueue source (`O_EVTONLY`, `.write`), handled in the kernel, never through `fseventsd`. Its listing is kept and diffed into created / removed entries.
- **Clean folders**: the other folders right inside a spine folder. Each is one FSEvents path, watched whole. An ignored *file* under a clean folder is still watched: only ignored folders make a spine.
- **Spine files**: the files right inside a spine folder, one FSEvents path each, and only for subscribers that want them (`WatchInterest.spineFiles`: `.none` for the tree, which needs entries only; `.all` for Changes and the code index; `.named` for Security's lockfile names). A file path matches only itself: an in-place write, an atomic save (rename over) and a delete arrive, and a sibling `f1.txtX` doesn't (checked with a throwaway stream, 2026-12-15).
- **Git state**: `<git dir>/index` and `HEAD` (a linked worktree's git dir is read from its `.git` file) for subscribers with `gitState` (Changes). `.git` itself isn't watched.
- **Outside a repository**, nothing is known to be ignored: the root is one path, watched whole, as before.

Sizes measured on 2026-12-15: bizbeecms 29 spine folders, 123 clean folders, 522 spine files (13 of them lockfile names); this repo 14 / 19 / 37.

**Replanning.** git is asked again, at most every 3 s and a second after the first sign, when the spine may have changed: an entry added or removed in a spine folder, a folder made or renamed inside a clean one (a first build's `target/`; its first events arrive until then), a `.gitignore` touched, or dropped events. When the paths change, a new stream starts before the old one stops: nothing falls between them, though an event may come twice. A plan that watches something it ignored before (a rule removed) sends `rescan`.

**Sharing and threads.** One `CheckoutRootWatch` per real path, shared by its subscribers. It is made with the first subscription and stopped with the last (`CheckoutWatchToken`, cancelled or released). Each has its own serial queue for git, kqueue and the stream: `FSEventStreamStart` / teardown are synchronous calls to `fseventsd` and take seconds when it is busy, so they never run on main or on a subscriber's queue. A batch (`CheckoutChangeBatch`: changes in real paths, `rescan`, `gitState`) is delivered on the subscriber's queue.

**Log.** Each stream start writes one `checkout-watch <root>: N clean folders, N files, N spine folders (kqueue), N ignored left out` line to the app log. `PerfTrace` spans `watch.plan` (warn ≥ 1 s) and `watch.stream.start` (warn ≥ 500 ms) go to `input-lag.log`.

## Checked in the Lab (2026-12-15, `fseventsd` still wedged)

- **Plans**: every checkout logged its plan, e.g. bizbeecms `123 clean folders, 13 files, 29 spine folders (kqueue), 67 ignored left out`. Only Security subscribed to it, so only its 13 lockfile names were followed.
- **Root (spine, kqueue)**: a folder made at the root of this repo showed in the tree within 2 s and went when removed.
- **Clean folder (FSEvents)**: a folder made in an expanded `icon-mockups/` showed within 2 s and went when removed.
- **Ignored folder**: a folder made in an expanded `.build/` did not show. Right-click ▸ Reload from Disk showed it.
- **Not shown**: an edit to a tracked file right inside a spine folder (`Vendor/SwiftTerm/LICENSE`) reached Changes only through its 10 s poll. A throwaway FSEvents stream, on a single file and on a folder, got no event at all in 24 s at the same moment, so `fseventsd` itself wasn't delivering. Check this again after `fseventsd` restarts.
