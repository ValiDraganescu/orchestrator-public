# Photo Cam (Chrome extension, every site)

Stream a photo instead of your camera. While a site has a camera track, a round 📷 pill sits bottom right (a red dot means the live camera is on; with a photo on, the pill shows the photo). Click it for the picker: **📷 Live**, your saved photos, **+ Photo**. Picking switches the outgoing video at once, mid-call, without the site noticing. The choice is remembered per site (origin). While a photo is on, the real camera is stopped and its light goes off. A site that starts on a photo never opens the camera (the mic still opens if asked for).

Chrome only (`manifest.chrome.json`). `build.sh` strips `src/photocam/` from the Firefox build.

## Files

| File | World | Role |
|---|---|---|
| `photo-cam-core.js` | both + node | Pure logic: `coverRect` (crop that fills the frame, portraits keep their upper part), `fitWithin`, `outputSize` (stream size), `choiceFor` (per-site choice), base64 helpers. Tested by `test/photo-cam-core.test.js` |
| `photo-cam.js` | MAIN, `document_start`, all frames | Wraps `MediaDevices.prototype.getUserMedia`; one `Pipe` per camera track |
| `photo-cam-bridge.js` | isolated, `document_start`, all frames | `chrome.storage.local` (photos, per-site choice, pill position), adds photos, posts the choice to the page, shows the pill while the page reports a camera |
| `photo-cam-panel.js` | isolated | The pill + picker in a closed shadow root. Thumbnails are canvases (a page CSP may block `data:` images) |

**The core is injected twice under two names.** Chrome injects a script file once per frame, in whichever world asks first, so the MAIN entry lists `photo-cam-core.page.js`, a copy `build.sh` makes in `dist/chrome`.

## The pipe

Every camera track a site gets is a `MediaStreamTrackGenerator`, fed by one of two sources:
- **Live**: `MediaStreamTrackProcessor` on the real track, frames passed through untouched.
- **Photo**: the photo drawn cover-fit onto an `OffscreenCanvas` at `outputSize` (the last real camera's size, else the site's constraints, else 1280×720), written as a `VideoFrame` 15 times a second. The real track is stopped.

Switching to live calls the inner `getUserMedia` again with the site's original constraints, plus any it applied since. `apply()` calls are serialised. The generator is decorated like Vanish Cam's: `label`, `getSettings/Capabilities/Constraints`, and `applyConstraints` come from the real track, or from its last snapshot while a photo is on (`frameRate` 15, the canvas size). `clone()` is ref-counted, and the last `stop()` ends the pipe. A real track that ends on its own (unplugged) ends every clone.

On Meet, Photo Cam's entry comes after Vanish Cam's in the manifest, so its wrap is outermost. Picking a photo stops Vanish Cam's camera too ("camera released"), and going live runs through Vanish Cam again.

Costs: in live mode every frame on every site goes through a processor and a generator. A site that needs the real track object (`ImageCapture.takePhoto`, camera pan/tilt/zoom) won't get it.

## Messages

`window.postMessage`, checked by `event.source === window`:
- page → bridge: `{source: "orc-photo-page", type: "hello"}` asks for the choice. `{type: "active", count, live, error}` shows or hides the pill.
- bridge → page: `{source: "orc-photo-bridge", type: "choice", mode, photoId, photo: Blob}`.

The bridge sends it at load, on `hello`, and on any `storage.onChanged` that moves this site's choice, so two tabs on one site stay in step. Only the photo picked for this site is ever posted to the page. A camera request waits up to 1.5 s for the first choice, then goes live.

**Not a security boundary.** A page can spoof bridge messages, or reach a native `getUserMedia` some other way. It is a convenience for sites you use. The browser's camera indicator stays the truth.

## Storage (`chrome.storage.local`, `unlimitedStorage`)

- `photoCam.index`: `[{id, w, h, thumb, added}]`, where `thumb` is a base64 JPEG ≤ 240 px.
- `photoCam.photo.<id>`: base64 JPEG ≤ 1920 px, quality 0.9. Re-encoded on add, with EXIF orientation applied.
- `photoCam.sites`: `{<origin>: {mode: "photo", photoId}}`. No entry means live. Deleting a photo drops the sites that used it.
- `photoCam.ui`: `{pos}`, the pill position.

At most 12 photos. Adding one also picks it for the current site.

## Verifying

- `pnpm test` (or `node --test test/photo-cam-core.test.js`).
- End to end: headless Chrome for Testing with the built extension (`enableExtensions`, `pipe: true`) and `--use-file-for-fake-video-capture=<clip>.y4m`, on a request-intercepted https page that calls `getUserMedia` and averages the `<video>` pixels.
  - Find the pill and the file input through the closed shadow root (`DOM.getDocument` with `pierce: true`), then `DOM.setFileInputFiles` a solid-colour PNG. The average should flip to the photo, back on 📷 Live, to the photo again, and start on the photo after a reload.
  - On `https://meet.google.com/…`, picking the photo also logs `[Orchestrator Vanish] camera released`.
