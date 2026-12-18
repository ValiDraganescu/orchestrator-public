# Watch video (`watch_video` MCP tool)

Lets any Orchestrator-managed Claude actually look at a video. Engine in `Sources/OrchestratorCore/VideoWatch/`, MCP surface in `Sources/orc/VideoWatchTools.swift`. Frames come from the pinned [claude-real-video](https://github.com/HUANGCHIHHUNGLeo/claude-real-video) (`crv`, MIT) CLI: ffmpeg scene-change + density-floor extraction, three-channel sliding-window dedup, and `MANIFEST.txt` with a timeline that places each frame inside its speech span (the transcript sits inside an untrusted-content boundary). **Speech is NOT crv's job**: Whisper is never installed. The transcript comes from subtitles, or from the app's own Parakeet models.

- **Tools**: `watch_video(source, inline_frames?, from?, to?, max_frames?, frame_width?, scene?, dedup_threshold?, adaptive?, text_anchors?, grid?, transcribe?, language?, why?, cookies_from_browser?, refresh?)` returns the manifest plus the first `inline_frames` (default 12, max 24) keyframes as JPEG image content, each preceded by a `frame i/n — frame_012.jpg @ 00:03:41 (reason)` label. With `grid`, up to 6 of crv's 3x3 contact sheets go inline instead. `get_video_frames(analysis_id | source, start_index, count | grids)` pages through the rest; `get_video_transcript(analysis_id | source, max_chars)` returns only the words. Control commands: `watch_video`, `video_frames`, `video_transcript` (`VideoWatchCommands`). `orc` resolves a relative `source` path against its own cwd, since the app runs elsewhere. It downsizes images to a 1568px long edge (ImageIO) before inlining them.
- **Pipeline (`VideoWatcher.run`)**:
  1. `VideoWatchMedia.prepare` puts the video at `<work>/media/source.<ext>`.
     - URL: `yt-dlp -J` for title / language / caption tracks. Then one download that also fetches ONE manual caption track (requested language → the video's own → English, exact code, never `--sub-langs all`), renamed to `media/source.srt`. If the download fails with captions, it is retried without them.
     - Local file: a symlink, plus a copy of the user's own `<name>.srt|.vtt`. Nothing is ever written next to the user's file.
  2. `ffprobe` checks for audio and embedded subtitle streams.
  3. No subtitles of any kind → `VideoWatchTranscriber`: ffmpeg extracts 16 kHz mono (only the `from`…`to` window), Parakeet transcribes it, and word timings are grouped into cues (new cue after a ≥0.8s pause, a sentence end, or ~7s / 110 chars). The result is written as `media/source.srt` in source-video seconds.
     - Models: `en` → TDT 0.6B **v2** (already downloaded by dictation); `ja` → TDT ja; `auto` and the other European languages FluidAudio's `Language` covers → **v3** (multilingual, ~460 MB, downloads once into the shared FluidAudio models folder).
     - Languages without a local model (zh, ko, ar, …) fall back to the platform's auto-captions (`fetchAutoCaptions`), else get no transcript.
  4. crv runs on the local file and reads the sidecar as "the video's own subtitles". It gets `--no-transcribe` when there is nothing to read, so it never asks for Whisper.
  5. `patchManifest` puts the real source + `title:` back and rewrites the transcript note to say where the words came from (platform captions / the file's subtitles / "transcribed locally by Parakeet TDT 0.6B v2" / why there are none).
- **Runtime (`VideoWatchRuntime`)**: provisioned on the first call under `<App Support>/<AppSupportNamespace.name>/video-watch/runtime/`, never on the user's PATH.
  - ffmpeg / ffprobe: the app's own (`BundledHelpers`, `Contents/Helpers/bin`; docs/architecture/bundled-tooling.md). Only an unbundled build falls back to an earlier nix out-link, the login PATH, then `nix build nixpkgs#ffmpeg-headless.bin --out-link …`. The shipped ffmpeg has no https: crv and yt-dlp give it local files only.
  - crv: a venv made by the app's uv with the **base** package only (pin `VideoWatchRuntime.crvVersion`) (`claude-real-video==<crvVersion>`: Pillow + yt-dlp with bundled deno, ~130 MB). Without the app's uv: one on the usual paths, else nix-built.
  - yt-dlp is upgraded in that venv (`updateYtDlp`, `yt-dlp[default,deno]`; crv asks only `>=`) when `yt-dlp.checked` is a week old, and when the first `yt-dlp -J` (or a YouTube download) fails; the call is retried once if the version changed.
  - A pin change deletes and recreates the venv, because `pip install` never removes old extras.
  - `provision.log` records every step. The app launches with launchd's bare env, so steps run with the login-shell PATH and `NIX_SSL_CERT_FILE` pointed at the nix CA bundle.
- **Cache (`VideoWatcher`, an actor, never main)**: `analyses/<key>/`, where key = SHA-256 of source (+ size/mtime for files) + language + cookies + every crv option.
  - Each folder holds `request.json`, `crv.log` (yt-dlp, ffmpeg and crv output), a `done` marker and `out/` (crv's output folder).
  - Repeat calls are instant, and concurrent calls for one key share a run.
  - `media/` and crv's `source.*` copy are deleted after a run. The newest 60 analyses are kept.
  - crv runs with `CRV_NO_MEMORY=1` and a 60-min timeout.
  - Subprocesses write to log files (an optional separate stdout file for `ffprobe` / `yt-dlp -J`) and finish through `terminationHandler`: no pipes, no `waitUntilExit`.
- Tests:
  - `VideoWatchTests`: validation, argv, cache key, cue grouping, SRT, caption-track choice, manifest patch, cached lookups, command shapes. With `VIDEO_WATCH_LIVE=1`: `testLivePipeline` (`say` English → v2), `testLiveMultilingual` (French, `auto` → v3) and `testLiveURL` (a captioned YouTube video).
  - `VideoWatchMCPTests`: the real `orc mcp` binary over stdio against a real ControlServer socket, asserting labelled image content.
