# Bundled tooling — helpers, the video workspace, localhost subdomains

What the app carries for features that need something outside Swift. The inventory of what it does **not** carry is at the end.

## Helpers: ffmpeg, ffprobe, uv (`Contents/Helpers/bin`)

`scripts/build-helpers.sh` (run by `make app` through the `helpers` target; a no-op while `Vendor/helpers/bin/.versions` matches) makes them into `Vendor/helpers/bin` (git-ignored, about 72 MB); `make app` copies them into `Contents/Helpers/bin` and signs each before the bundle, `scripts/dist.sh` with the hardened runtime. Every download is pinned by SHA-256.

- **ffmpeg + ffprobe 9.1**, built from source, static, **LGPL**: dav1d (AV1 decoding) and LAME (MP3) built in, everything else FFmpeg's own or macOS (VideoToolbox, AudioToolbox, zlib, iconv). The script refuses a binary that links anything outside `/usr/lib` and `/System`. Not in it: x264 and the GPL filters (`boxblur`; use `gblur`, encode with `h264_videotoolbox`), and **TLS** (FFmpeg 9 dropped SecureTransport): every caller hands it local files. yt-dlp downloads with its own HTTP code and gives ffmpeg the merge and the conversion.
- **uv 0.14.0**, Astral's release binary: makes watch_video's venv (crv, yt-dlp) and runs the video agent's tools (`uv run --script`); it fetches Python itself, into uv's usual folders.
- Build-time only: nix supplies meson, ninja and pkg-config (`nix build --no-link`), with a PATH that sees nothing else from nix or Homebrew.
- **Their licences travel with them** (the LGPL and MIT ask for it): the script copies each one's from its pinned source archive (uv's `LICENSE-MIT` from its tag, since the release archive has none) into `Vendor/helpers/licenses` with a `README.txt` naming the versions, even when the binaries are current, and `make app` puts them in `Contents/Resources/Licenses` with gl-transitions' (below).

## The video engine's transitions (`Orchestrator_OrchestratorVideo.bundle`)

22 transitions from gl-transitions (MIT) as Core Image Metal kernels: `scripts/build-video-kernels.sh` translates them (`scripts/video-transitions/`) and compiles `Sources/OrchestratorVideo/Resources/VideoKernels.metallib`, which is checked in, so `make app` needs no Metal compiler; the bundle is copied into `Contents/Resources` like Core's. Their licence is `scripts/video-transitions/LICENSE-gl-transitions`, shipped as `Licenses/gl-transitions-LICENSE`. Details: `Sources/OrchestratorVideo/CLAUDE.md`.

Who finds them: `BundledHelpers` (`OrchestratorShared`), from the running executable, so the app and `orc` agree. `VideoWatchRuntime` (watch_video, the Audio tab's YouTube downloads) prefers them; without them (`swift run`) it falls back to an earlier nix out-link, the login PATH, then `nix build`. Every terminal gets the folder **last** in its PATH (`Shell.defaultEnvironment`): it fills a gap and never shadows the user's own ffmpeg or uv. The video tools find ffmpeg beside `$ORCHESTRATOR_BIN` (`lib._bin`). The Doctor's `cli.helpers` checks them.

**yt-dlp** lives in watch_video's venv, not here: YouTube breaks older releases every few weeks, so `VideoWatchRuntime.updateYtDlp` upgrades it when the last check is a week old and whenever a download or a first metadata read fails (that run is retried once when the version changed).

## The video workspace's files

`Sources/OrchestratorCore/Resources/video-workspace/` (`CLAUDE.md`, `.gitignore`, `tools/`, `.claude/skills/orc-video-creator/`) is copied into `<App Support>/<AppName>/video/` by `VideoWorkspaceFiles.sync` on every provisioning, with the default skills' rule (`DefaultSkillsSync.syncFiles`): an unedited older version (its hash in `video-workspace/shipped-hashes.txt`, kept by `scripts/skill-hashes.sh`, checked by `make lint`) is replaced, a file the agent changed stays; dropped shipped files are removed from `tools/` and the skill's folder; what changed is committed in the workspace's git. The words come from `orc video words` (Parakeet v2, FluidAudio linked into `orc`).


## Localhost subdomains

Vendored `setup-local-https.sh` + lib tree at `Sources/OrchestratorCore/Resources/localhost-subdomains/`, bundled into `Contents/Resources/`. Resolved by `LocalhostSubdomains.scriptPath()`. Two MCP tools: `list_localhost_subdomains` (pure read of `~/.local/dev-certs/{Caddyfile|nginx.conf}` + `domains.txt`) and `create_localhost_subdomain` (spawns a top-level plain shell, feeds `<script> https://<sub>.localhost localhost:<port>` into the PTY 250ms after spawn so the user can answer sudo prompts in that terminal).

## Not bundled, on purpose

| Need | Used by | Where it comes from |
|---|---|---|
| Parakeet TDT v2 (443 MB), v3 (461 MB, non-English watch_video), TDT ja, EOU (214 MB), Kokoro (~100 MB) | dictation, the Assistant's voice, video words, watch_video, narration, `speak` | FluidAudio downloads each on first use: the speech models into `~/Library/Application Support/FluidAudio/Models/`, Kokoro into `~/.cache/fluidaudio/Models/` (Doctor `models.*`; the Welcome tour offers the downloads) |
| yt-dlp | YouTube downloads, watch_video | watch_video's venv, kept current (above) |
| Python, numpy, Pillow | the video tools | uv, on first run |
| Sound effects (Kenney's CC0 packs, about 12 MB) | the video agent's `tools/sfx` | downloaded from OpenGameArt the first time it searches, pinned by SHA-256, into the workspace's `library/sfx/` |
| Language servers | code completion | installed with pnpm on demand (`OrchestratorCodeIntel`) |
| llama.cpp and GGUF models | local models | the user, with the `orc-local-models` skill |
| `claude`, `grok`, `gh` | agents, PR reviews | the user: each has its own login and updates |
| git, Node + a package manager, Docker, Swift / Rust / Go toolchains, ssh | worktrees, the Project tree, Security's images, completion, database tunnels | the user's machine |
