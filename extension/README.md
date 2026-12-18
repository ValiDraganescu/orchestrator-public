# Orchestrator Extension

Browser extension for the Orchestrator app: password autofill from the
vault,
X drafts — fill agent-written posts and threads into x.com's composer
(see `Sources/OrchestratorCore/XDrafts/CLAUDE.md`) — and YouTube
downloads: a "⬇ MP3 | MP4" pill in a watch page's action bar that has
the app download the video into the Audio tab's folder for that format
(`src/content/youtube.js`; see `Sources/Orchestrator/Views/AudioPlayer/CLAUDE.md`). The toolbar popup
lists X drafts. Chrome and Firefox (128+).

**Vanish Cam** (Chrome, Google Meet): a "Vanish Cam 🤙" card on the call.
Press **Learn room** and lean left and right for a few seconds. Hold 🤙,
👍 or an open palm ✋, or wave bye 👋, and you dissolve out of your camera into the empty room. The others
see the room, you stay in the call. Hold any again (or **Come back**,
⌥⇧V) to return. Each gesture can be switched off on the card. Tick 🐟 and tropical fish swim across your camera, some in front of you, some behind. Tick 🌊 and the Orchestrator's Sea Floor wallpaper is your background, live (needs the Orchestrator app installed). Everything runs locally with bundled MediaPipe models; see
`src/vanish/CLAUDE.md`.

**Photo Cam** (Chrome, every site): while a site uses your camera, a
round 📷 pill sits bottom right. Click it, add a photo (**+ Photo**) or
pick one, and the site streams that photo instead of your camera; the
real camera turns off. **📷 Live** brings the camera back, mid-call. The
choice is remembered per site, so the next call starts on the photo
without opening the camera at all. See `src/photocam/CLAUDE.md`.

## How it works

The extension talks to the Orchestrator macOS app over a Chrome/Firefox
**native messaging host** (id `com.orchestrator.assistant`). The app
ships an `orc` binary that registers as that host and answers three
events: `password_search`, `password_fill`, `password_save`. Touch ID
gates each fill / save.

## Build

```sh
./build.sh
```

This produces:
- `dist/chrome/` — load this directory unpacked in Chrome.
- `dist/firefox/` — load `dist/firefox/manifest.json` as a temporary
  add-on in Firefox.

Each `dist/<browser>/manifest.json` is the browser-specific manifest
copied into place so Chrome and Firefox can load the same `src/` tree.

## Install in Chrome

1. Run `./build.sh`.
2. Open `chrome://extensions`, toggle **Developer Mode** on.
3. Click **Load Unpacked** and select `dist/chrome/`.
4. Copy the auto-generated extension ID shown on the card.
5. Open Orchestrator → **Settings → Extension → Install Chrome** and
   paste the ID. This writes the native messaging host manifest at
   `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.orchestrator.assistant.json`
   (and the equivalent Chromium / Brave / Arc / Edge paths).
6. Reload the extension card once after installing — Chrome only
   connects to the host on first message.

## Install in Firefox

1. Run `./build.sh`.
2. Open `about:debugging` → **This Firefox** → **Load Temporary Add-on**.
3. Pick `dist/firefox/manifest.json`.
4. The extension ID is `orchestrator@orchestrator.dev` (set in
   `manifest.firefox.json` under `browser_specific_settings.gecko.id`).
5. Open Orchestrator → **Settings → Extension → Install Firefox**. This
   writes the host manifest at
   `~/Library/Application Support/Mozilla/NativeMessagingHosts/com.orchestrator.assistant.json`
   with the gecko id allow-listed.
6. Temporary add-ons are unloaded when Firefox quits — repeat steps
   2–3 after each restart.

## Development

After editing files under `src/`:

1. Bump `version` in `manifest.chrome.json`, `manifest.firefox.json` and
   `package.json` (SemVer; every change that reaches the browser gets one).
1. Run `./build.sh`. It stamps `dist/<browser>/build.json` with the build
   time; the popup header shows `v<version> · <build time>`, so you can
   see which build the browser is running.
2. Chrome: hit reload on the extension card.
3. Firefox: re-load the temporary add-on at `about:debugging`.

## Logs

Every module logs with a prefix you can grep in the devtools console:

- `[Orchestrator]` — main content script
- `[Orchestrator Passwords]` — password module
- `[Orchestrator bg]` — background script
- `[Orchestrator bg x-drafts]` — X drafts relay (native port for media)
- `[Orchestrator Vanish]` / `[Orchestrator Vanish engine]` — Vanish Cam page script / MediaPipe iframe
- `[Orchestrator Photo Cam]` — Photo Cam (page wrap + bridge)
- `[Orchestrator x-drafts]` — X drafts on x.com (fill method used, recorded posts)
- `[Orchestrator youtube]` — the YouTube download pill

## Tests

```sh
pnpm install
pnpm test
```
