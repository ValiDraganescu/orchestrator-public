# Vanish Cam (Chrome extension, Google Meet)

"Log off" a meeting without leaving it: hold a 🤙, a 👍 or an open palm ✋ for ~0.6 s, or wave bye 👋 and you dissolve into teal particles. The others see your empty room. Hold any of them again (or press Come back / ⌥⇧V) and you dissolve back in. Each gesture has its own toggle on the card (settings `gesture` = 🤙, `thumbs` = 👍, `palm` = ✋, `wave` = 👋), because 👍 and a waved hello are also everyday call gestures. You stay connected throughout. Inspired by [@livingoffai's post](https://x.com/livingoffai/status/2116962085665956307), itself a 🤙 take on VanishCam's ✌️.

Chrome only (`manifest.chrome.json`). It needs insertable streams and a MAIN-world content script at `document_start`. `build.sh` strips `src/vanish/` from the Firefox build.

## Files

| File | World | Role |
|---|---|---|
| `vanish-bridge.js` | isolated, `document_start` | Tells the page world the engine URL (`window.postMessage` + `<html data-orc-vanish-engine>`), because that world has no `chrome.runtime` |
| `vanish-core.js` | MAIN + node | Pure logic: `isShaka`, `isThumbsUp`, `isOpenPalm`, `wavingHand` + `WaveDetector`, `GestureGate`, `RoomModel` (learn + push-pull guess), mask resample/dilate/hold, `Transition`. Tested by `test/vanish-core.test.js` |
| `vanish-fish.js` | MAIN + node | 🐟 `School` (spawn, swim, bob, leave; tested by `test/vanish-fish.test.js`) + `Aquarium` (draws it: procedural sprite atlas, bending strip so the tail beats) |
| `vanish-gl.js` | MAIN | `Compositor`: WebGL2 dissolve shader (fbm noise front, bottom first, teal edge) + alpha-blended teal point particles + the fish |
| `vanish-panel.js` | MAIN | `Panel`: draggable card in a closed shadow root (preview, status, gesture hold meter, Learn room, Vanish/Come back, 🤙 / 👍 / ✋ / 👋 / 🐟 / Mute-mic toggles). Collapses to a 🤙 pill |
| `vanish-cam.js` | MAIN, `document_start` | Wraps `MediaDevices.prototype.getUserMedia`, runs the frame pipeline, state and wiring |
| `engine.html` / `engine.js` | extension iframe | MediaPipe hand landmarker + selfie segmenter (landscape), plus `chrome.storage.local` (room per camera, panel settings) |

## How a frame flows

`getUserMedia({video})` → the real track → `MediaStreamTrackProcessor` → per frame:
- Every ≥70 ms, while the engine is idle, a 384-px `ImageBitmap` is transferred to the engine iframe. It returns hand landmarks and a person-confidence mask. Every ≥300 ms (every sample while learning) a 640-px RGBA copy of the same frame is kept for the room.
- Progress 0, no particles alive and 🐟 off: the frame passes through untouched (no GPU work).
- Otherwise the `Compositor` draws live + room + mask, and a new `VideoFrame` from its canvas goes to the `MediaStreamTrackGenerator` that Meet holds in place of the camera track.

The generator track is decorated so Meet sees the camera: `label`, `getSettings/Capabilities/Constraints` and `applyConstraints` forward to the real track, `clone()` is ref-counted, and the last `stop()` stops the real camera. Audio tracks are never replaced. With "Mute mic while gone" on they are only `enabled = false` while you are gone.

Fallback without insertable streams: `<video>` → WebGL canvas → `captureStream(30)` (always composited).

## Why the engine is an iframe

A `chrome-extension://…/engine.html` iframe (web-accessible to `meet.google.com` only) runs MediaPipe's WASM under the extension's CSP (`'wasm-unsafe-eval'`, set explicitly in the manifest) instead of Meet's. It runs in the extension's process instead of on Meet's main thread, and with bundled models, so nothing is fetched at run time. Messages are origin-checked both ways. It is also the only place with `chrome.storage`.

## The room

`RoomModel` keeps a running mean per pixel, learned only where the dilated person mask says background:
- **Learn room**: reset, then about 4 s at every sample with uncapped weight. The window extends until ≥8 masked samples have arrived (cap 12 s). Lean left and right and it sees behind you.
- **Passive refresh**: always on, cap 40, stricter threshold. Keeps the light current and fills in what moving reveals.
- `render()` fills pixels it never saw with push-pull. The share it filled is the "N% was never seen and is guessed" in the status.
- Saved as JPEG per `deviceId` on learn and when the last camera stops. Restored (seeded with weight 3) on the next call: "Room from your last call".

While gone, the outgoing frame is the live camera with the room composited where the person mask is. The mask is dilated by 7 px at 384 px wide and held one sample (`maxInto` at 0.9) so motion leaves no sliver. A mask older than 1.2 s hides the whole frame. If the compositor fails, `hideFrame` shows the still room (or black). **Never the real camera while progress > 0.**

## 🤙, 👍, ✋ and 👋

`isShaka` reads 21 landmarks (x and z scaled by the frame aspect): thumb and pinky extended, index/middle/ring folded, thumb–pinky spread > 1.25 palm. `isThumbsUp`: thumb extended and pointing up (within ~40° of vertical, its tip above every finger landmark), all four fingers folded; thumbs-down and sideways thumbs don't count. `isOpenPalm`: index, middle, ring and pinky straight, the hand upright (wrist → middle knuckle within ~45° of vertical, middle fingertip a palm above the wrist), thumb in or out, either side of the hand. 👋 is motion, not a pose: `wavingHand` (≥3 fingers straight, fingertips above the wrist; looser than ✋ because a wave tilts the hand) gives the palm centre, and `WaveDetector` counts side-to-side direction changes of at least 0.3 palm. Two within 1.6 s = a wave, and it fires at once through `GestureGate.trigger`. Losing the hand for 350 ms starts over. Sampling runs up to every 50 ms so a ~250 ms swing gets samples. Any held gesture (if its toggle is on) feeds one shared `GestureGate`, and the log names which fired (`vanish 👍`). `GestureGate` fires after a 600 ms hold. Missed detections up to 250 ms don't break a hold, but sampling pauses don't count as misses. After firing it re-arms only once the hand has been gone 400 ms (a hand still up and open counts as there, via `update(seen, now, busy)`, so one long bye wave toggles once) and 2.5 s have passed (`cooldownMs` set in `vanish-cam.js`).

## 🐟 Fish

The 🐟 toggle (setting `fish`, off by default) sends tropical fish (clownfish, blue tang, yellow tang, royal gramma; drawn on a 2D canvas once, no assets) across the outgoing frame, up to 5 at a time, entering at one edge and leaving at the other. Each fish is either **behind** you (0.18–0.28 frame heights long, slower, a little hazy, hidden wherever the person mask says "person") or **in front** (0.3–0.45, drawn over everything), 50/50. Behind fish are drawn first. A mask older than 1.2 s counts as "all person", so behind fish hide rather than swim over your face. While you are gone (progress → 1) nothing occludes them. Fish on means every frame is composited (no passthrough). Turning it off clears the tank.

## Building

`build.sh` → `scripts/vanish-assets.sh dist/chrome` copies `vision_bundle.mjs` + `vision_wasm_internal.{js,wasm}` from the pinned `@mediapipe/tasks-vision` (package.json). It also downloads `hand_landmarker.task` and `selfie_segmenter_landscape.tflite` (versioned `/1/` URLs, sha256-pinned in the script) into `extension/.cache/` once. To upgrade, bump the package (run `cve_check_package` first) or the model URL + hash together.

## Verifying

- `pnpm test` (or `node --test test/vanish-core.test.js test/vanish-fish.test.js`): classifier against synthetic hands, gate timing, room learn/guess, masks, transition, fish school.
- Fish: tick 🐟 in the e2e page, screenshot the `<video>` every 0.5 s. To see occlusion plainly, set `const behind = true` in the built `dist/chrome/src/vanish/vanish-fish.js` and reload the extension (the next build undoes it).
- End to end: headless Chrome with `--use-file-for-fake-video-capture=<clip>.y4m`, the built extension loaded over the debugging pipe, and a request-intercepted `https://meet.google.com/…` page with a Meet-like CSP + Trusted Types that calls `getUserMedia`. Click Learn room (closed shadow root: `DOM.getDocument` with `pierce: true`, click by box model), then screenshot the `<video>`. Use a clip with leans and a 🤙. Logs prefixed `[Orchestrator Vanish]` (page) and `[Orchestrator Vanish engine]` include `engine N ms/frame, M analyses/s` every 15 s.
