# Grok Video (`grok_video` MCP tool): video generation

xAI Imagine video (`grok-imagine-video`) through the same Grok Build CLI, login, isolation and run layout as `grok_image` (`../GrokImage/CLAUDE.md`): its own empty `<App Support>/<AppName>/grok-video/workspace`, `ORCHESTRATOR_*` scrubbed, request via `--prompt-file` + `--verbatim`, the same `--disallowed-tools`. Engine in `Sources/OrchestratorCore/GrokVideo/`, MCP surface in `Sources/orc/GrokVideoTool.swift`, control command `grok_video` (off the main actor).

- **Grok's tools** (`--tools image_gen,image_to_video,reference_to_video`). Grok has no text-to-video tool.
  - `image_to_video {image, prompt?, duration 6|10, resolution_name 480p|720p}`: the image is frame 1 and sets the aspect ratio.
  - `reference_to_video {prompt, images ≤14, first_frame, last_frame, keyframes ≤4, voices ≤3, aspect_ratio, duration 1–15, resolution_name}`: prompt tags `<IMAGE_i>` follow upload order first_frame → images → keyframes → last_frame, voices are `<AUDIO_i>`.
- **Modes** (`GrokVideo.Mode`, chosen from the arguments):
  - `prompt`: prompt only. `image_gen` stages the opening still, then `image_to_video` animates it, one still per video.
  - `animate`: `image` given. `image_to_video`. `aspect_ratio` is rejected because the image decides it.
  - `reference`: any of `reference_images`, `last_frame` or `voices` given. `reference_to_video`, with `image` as `first_frame`.
  - `keyframes` are not exposed.
- **Arguments**:
  - `prompt` (≤20k), `count` 1–4, `duration` (6/10, or 1–15 in reference mode; default 6), `resolution`, `aspect_ratio` (1:1, 16:9, 9:16, 4:3, 3:4, 3:2, 2:3).
  - `output_dir` + `name` (default `grok-video`; `GrokImage.freePath` never overwrites), `enhance`, `model`.
  - The shared fields are validated by `GrokImage.Request`, image paths by `GrokImage.validateReference`.
- **Result**:
  - `GrokImageRun.parse(ndjson:tools:)` reads `{"type":"ImageToVideo"|"ReferenceToVideo","path":"~/.grok/sessions/<cwd>/<session>/videos/N.mp4",…}`.
  - Each video is copied to `runs/<stamp>/videos/` (newest 50 runs kept, 30-minute timeout) and to `output_dir`.
  - `GrokVideoFrames` (AVFoundation) extracts stills at 5 %, 50 % and 95 % into `runs/<stamp>/frames/`, plus the video's size and length. The MCP result inlines them; prompt mode also reports the opening still's path.
- **Account gates** come back as a failed call, and Grok is told not to retry them:
  - Zero Data Retention: "unavailable under zero data retention". Turn ZDR off in `grok` → `/privacy`, or set `tools.zdr_video_output_s3`.
  - A non-SuperGrok tier: "SuperGrok feature".
- **Measured**: a prompt-only 6 s 480p video (still + animation) takes about 35–60 s and about $0.01 of Grok tokens (video generation is billed separately on the account).
- **Tests**: `GrokVideoTests` covers validation and modes, the instruction, argv, stream parsing, stills from a writer-made MP4, and a fake `grok` end to end (no-overwrite, env scrub). `GROK_VIDEO_LIVE=1 swift test --filter GrokVideoTests/testLiveAnimate` makes a real prompt-only video.
