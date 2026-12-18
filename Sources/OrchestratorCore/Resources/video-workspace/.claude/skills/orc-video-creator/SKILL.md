---
name: orc-video-creator
description: Edit a video by editing one file and running the workspace's tools - understand the footage (words, sound, frames, on-screen text), cut, speed up, blur, join, lay out (host and screen side by side, picture in picture), add text, pictures, music, effects, animations and transitions, find free stock pictures, videos and sounds with their credits, render and check the result. Use for any request about making, cutting, cleaning up or checking a video or a recording, and when asked to improve a video tool, make a new one, or improve this skill.
---

# Editing a video

Run the tools from the workspace folder. `tools/list` names them all; `tools/<name> --help` says how each is used.

## Order of work

0. **Bring the files in.** `tools/add PROJECT FILE…` puts the recordings, pictures and sounds the user gives you in `projects/<name>/media/` (APFS clones: instant, no extra space, the originals untouched) and adds the recordings to `sources` as `media/…`. The user sees that folder in the Video tab's Files. Work on the copies from then on.
1. **Understand.** `tools/words FILE` (what is said, every pause), `tools/frames FILE --every 4` (open every sheet with Read), `tools/text FILE` (everything readable on screen; `--private` finds only what has a recognisable form, such as e-mail addresses and phone numbers). A recording can have several audio tracks: check with ffprobe; often track 0 is the microphone and track 1 the computer's sound (`--track 1`).
2. **Decide.** Write `projects/<name>/edit.json`. Say in each clip's `note` why it starts or ends there. Cut first; lay out, add text, music and transitions after the cuts hold. A video longer than about a minute, or made of parts (an intro, each step, an ending), is made of **scenes** (below): one file per part, worked on and checked one at a time.
3. **Place.** `tools/snap PROJECT` moves cuts out of sounds. Read what it moved: it can put back an "uh" you removed. Mark those clips `"keep": true`.
4. **Look.** `tools/look PROJECT 1.5,4.6,15` draws the finished video at those seconds, layers and all, in a second, as a sheet to open with Read. Look at every entrance, exit and transition you add, halfway through as well as after.
5. **Draft.** `tools/render PROJECT --draft`, then `tools/check PROJECT --draft`. Open the cut sheets. Fix, repeat. With scenes, draft and check the scene you changed: `--scene NAME` on both.
6. **Finish.** `tools/render PROJECT`, `tools/check PROJECT`, and `tools/text` with `--private` on the final file if it is a screen recording.
7. **Report.** Length before and after, what was cut, what was blurred, what was blurred because it was unrelated, what personal data still shows, and anything you were unsure about, with times in the final video.

## edit.json

```json
{
  "title": "…", "size": [1920, 1080], "fps": 60,
  "mic": 0,                          // audio track used for the sound
  "loudness": -16,                   // LUFS; -14 for YouTube and social
  "sources": { "a": "media/recording.mp4" },   // relative to the video's folder, or a full path
  "blur": [ { "src": "a", "in": 12.0, "out": 16.5, "box": [x, y, w, h], "note": "phone number" } ],
  "clips": [
    { "src": "a", "in": 1.7, "out": 9.33, "note": "intro" },
    { "src": "a", "in": 35.15, "out": 46.5, "speed": 6, "note": "typing, fast" },
    { "src": "a", "in": 50, "out": 52, "mute": true }
  ]
}
```

(The real file has no comments.) Every time of a clip or blur is in seconds of the **source**, also for blurs, so a blur stays on its spot when clips move. `box` is in source pixels and must use even numbers. Clips play in order. A clip with a `speed` has no sound. Use the source's own size unless the user asks for another.

**Layers, placement, transitions, effects, text, pictures, music: read `layers.md` beside this file** before using any of them. In short: clips take `frame`, `crop`, `radius`, `effects`, `keys`, `transition`; `layers` hold `video` (also `"follow": true`, the same footage again with another crop), `image`, `text` (looks: `lower-third`, `title`, `caption`, `tag`, `ticker`), `color` and `audio`, timed in seconds of the finished video.

The user watches in the app's Video tab: it plays `edit.json` directly (no render needed) and shows the change about a second after you save the file. So save the file whenever it is in a state worth seeing, and **commit after each finished change** with a message that says what changed in the video: each commit is a version the user can look at and go back to. A message that starts with "At 0:54.8 (clip 19, b at 58.8 s)" points at that moment.

## Scenes

A video can be scenes one after another, each in its own file, so a change to one part is made, looked at, rendered and checked alone, and the final render makes again only the parts that changed (it keeps the rest in `cache/render/<name>/`).

```json
// edit.json: what is the whole video's
{ "title": "…", "size": [1920, 1080], "fps": 30, "mic": 0, "loudness": -16,
  "sources": { "a": "media/host.mp4", "b": "media/screen.mp4" },
  "scenes": ["intro", "signup", "ending"],
  "blur": [ … ],                       // about a recording, wherever it shows
  "layers": [ … ] }                    // over every scene: music, a logo, a ticker, the host's camera all through
// scenes/signup.json: one scene
{ "note": "making the account, the form sped up",
  "clips": [ … ], "blur": [ … ], "layers": [ … ] }
```

- **Times in a scene's file count from the scene's start**: a layer's `at: 2.5` is 2.5 s into the scene, `{"clip": 3}` the scene's third clip, `{"src": "a", "t": 35.1}` that moment of the recording in this scene. Clip times stay seconds of the source, as always.
- A scene's first clip's `transition` is how the scene comes in over the one before (the two overlap by its length). A scene lasts as long as its clips, or its pictures when they go on longer (an end card); the next starts there.
- The whole video's `layers` (in `edit.json`) are drawn over every scene's. Anchor one to a scene so it moves with it: `{"scene": "signup", "offset": 1.5}`, or `{"scene": "signup", "clip": 2, "offset": 0.4}`. Plain seconds there are seconds of the whole video.
- `tools/scenes PROJECT` lists them (where each is, clips, layers, note). `tools/scenes split PROJECT intro@1 signup@6 ending@14` makes a video without scenes into scenes starting at those clips, and checks every clip and layer stayed where it was; `tools/scenes add PROJECT NAME [--after NAME] [--note TEXT]` adds an empty one. Give each scene a `note` saying what it is for.
- **One scene at a time**: `tools/look PROJECT 1.2,3 --scene NAME` (seconds of the scene), `tools/render PROJECT --scene NAME --draft`, `tools/check PROJECT --scene NAME --draft`, `tools/snap PROJECT --scene NAME`. A scene's render ends where the next scene comes in. Then the whole video: its render keeps every part whose drawing didn't change.
- What makes a scene render again: anything drawn in it. A scene that gets longer or shorter moves the ones after it; they are kept unless a whole-video layer that moves through time (a ticker, keys, a slow zoom) shows in them.
- **Commit after each finished change to a scene**, the message starting with its name: `signup: the form at 6×`. The user can go back to an earlier version of one scene without losing the others' later work.

## Stock pictures, videos and sounds

When the video needs something the user didn't give you (a city at night behind a title, a whoosh under a transition, music for the intro), find it with `tools/stock` or `tools/sfx`, never from elsewhere on the web: their licences allow use in the user's videos, and they record each file's credit.

1. `tools/stock search picture|video|sound WORDS… [--shape wide] [--effect | --music]` lists numbered results and writes a sheet of them (open it with Read). Search in English, in plain words for what is seen or heard ("rain on a window", not "melancholy").
   **Sound effects first from the library on this Mac**: `tools/sfx search WORDS…` (clicks, confirmations, switches, beeps, lasers, cards, coins, doors, footsteps, short jingles; Kenney's CC0 packs, fetched the first time, and any folder the user added with `tools/sfx add`). It has no whooshes, risers or impacts: `tools/sfx make whoosh|swish|riser|boom|hit|pop|ding|click|tick|glitch [--dur S] [--pitch X] [--seed N]` makes one here (no licence, no credit; try it without `--project` first, it lands in `cache/sfx/made/`). Openverse (`tools/stock search sound … --effect`) for real recordings: rain, crowds, traffic.
2. **Propose, then wait.** Pick the few you'd use and show them to the user as cards in the Video tab: `tools/stock propose PROJECT 3 5 7 --note "for the opening"` (numbers of the last search, or REFs), `tools/sfx propose PROJECT 2 4`. In your message say what each would do in the video. The user plays the sounds and looks at the pictures there; their pick comes to you as `Use proposal 2 (pexels:photo:123, “Sunset”).` A new proposal replaces the last one. Bring nothing in before they agree, unless they told you to choose.
3. `tools/stock get PROJECT 3 5` (`tools/sfx get PROJECT 2`) downloads them into `media/` and records source, author, licence and credit in `projects/<name>/credits.json`. Use them by their `media/…` path, and commit `credits.json` with the edit.
4. Something you make yourself (a picture drawn with Pillow, a sound from ffmpeg): `tools/stock note PROJECT media/FILE "what it is and how you made it"`. `tools/sfx make --project` records its own.
5. `tools/render` writes `renders/<name>-credits.txt`; `tools/check` lists what must be credited and fails on a media file with no record. **CC BY means the credit must appear**, in the video's end card or its description: tell the user which and where when you hand over the video.

Searching asks the libraries the user has keys for (Settings → Video); Openverse needs none but allows only a few searches a day without one. When `search` says a library wasn't searched, say so once and go on with the others. Each library limits searches: search with care, not one word at a time.

## When the video is for a project

A video can be for one of the user's projects (an app, a site, a library): `projects/<name>/project.json` names it (`id`, `name`, `path`, its main checkout) and your first message said so. The app writes that file when the user picks the project in the Video tab; never write it yourself. You then run as one of that project's terminals, so the Orchestrator tools answer for it:

- **Its docs**: `docs_info` first (where they are and whether they are set up), then `docs_kb_search` / `docs_kb_show` (the knowledge base: how things work, names, decisions), `docs_feature_list` and the feature folders (what each feature is for, its design screens), `docs_project_tree` (the product's pages and screens, with the features on each), `docs_page_shot` (a picture of a design screen or doc page, to show or to match). Read the profile (`project.md` in the docs folder) for what the product is and what it's called.
- **Its artifacts**: `artifact_list`, `artifact_schema`, `artifact_query` (pages with their own data: a dashboard, a report).
- **Its code**: read it under `path` for exact names, wording on screen, the colours and fonts of the product's own look.
- **Its agents**: `list_agents` shows who works there; ask one with `send_agent_message` only for something only it knows (what a feature it just built does), in one short message, and never ask a busy one twice.

Use them to get the product right: its real names, its words, what a feature does, what to show. **Read, don't change**: no feature claims, no new knowledge documents, no edits to the project's code, docs or data, no worktrees, unless the user asks for exactly that. Your work, the tools and the commits stay in this workspace.

## When the user points at something

The user points from the Video tab (right-click on the timeline or the picture, or Tell the Agent); the app types a note into your prompt. Read them exactly; numbers count from 1, as in `edit.json`, and times are as the app saw the file when they pointed (if you changed the edit since, find the thing by its name, text or source time, not its number):

- `In product-tour, at 0:15.1 (clip 5, a at 19.8 s): …` a moment: on screen time, the clip, the source moment.
- `[layer 8 “coming up”: video of b 60.00–68.00 s, on screen 0:14.0–0:22.0]` `layers[7]`; the name is its `name` (or its text or file).
- With scenes, numbers count in their file: `[clip 2 of scene “signup”: …]` is `clips[1]` of `scenes/signup.json`, `[layer 3 of scene “signup” …]` its `layers[2]`, `[layer 1 of the whole video “music bed” …]` `layers[0]` of `edit.json`. `[scene 2 “signup”: on screen 0:23.5–0:32.4]` is the whole scene. A moment says its scene: `In demo, at 0:26.4 (scene “signup” at 0:02.9, clip 2 of it, a at 35.1 s): `. The user may be looking at one scene alone in the tab: their notes then all name it.
- `[clip 5: a 15.50–28.80 s, on screen 0:11.3–0:24.6]` `clips[4]`. `[a part that was cut: a 12.00–15.50 s]` footage the edit leaves out.
- `[the words “install the plugin”: a 15.62–16.90 s, on screen 0:11.4]` those words in the source's transcript (`tools/words`).
- `[blur 3 “phone number field”: b 16.30–28.65 s]` `blur[2]`. `[the push-left transition into clip 6: 0.50 s from 0:23.7]` that clip's `transition`.
- `[the spot x 1210, y 540 of the 1920×1080 canvas, at 0:15.1]` a point of the canvas, top left origin, as `frame` uses: "put it here", "what is this".
- `…, in the earlier version 8109d9d]` they were looking at that version, not the present one.
- A file path in the prompt: they dragged it from the Files pane (the video's `media/`, a render, a tool).

Several notes can come in one message: "make [layer 8 …] smaller and move it to [the spot …]". When one is ambiguous, `tools/look` that moment and say what you see before changing anything.

## Judgement

- Waiting (a page loading, an assistant thinking): cut it. Keep about a second of the result before the next sentence.
- Typing or clicking through a form: speed it up 4-6 times rather than cutting, so the viewer sees what was filled in.
- Cut false starts and repeated words. Cut an "um" only when there is a dip in the sound on both sides.
- Leave 0.15 s before a sentence and 0.2-0.3 s after it.
- Never cut words that change the meaning. When unsure, keep it and say so.
- **Hide what isn't part of the video, without being asked.** First say in one line what the video is about. Then anything on screen that belongs to something else is hidden: names of other projects, products, clients or people; lists of recent files, chats, documents or artifacts; other browser tabs and bookmarks; notifications, mail and messages; calendars; file paths and terminal output of other work. No tool recognises these: read the `tools/text` output and the frames and ask of each name "does the viewer need this?". Not sure: blur it and say so.
- Private data is always hidden: phone numbers, addresses, passwords and password lists, keys, codes, other people's details. Ask about the user's own e-mail address or name when it is part of what is shown.
- Cut it out when the moment isn't needed, otherwise blur. Blur the whole card or row, not just the words: thumbnails can be readable too. Use `tools/changes --box` to find the exact frames, and overlap by 0.05-0.1 s. When a menu opens over the blurred spot, split the blur so the menu stays sharp.
- Check the result with `tools/text` on the render, with `--find` and the names you hid.

## What is known to be wrong

- The speech model stretches a word over the silence after it. `words` corrects the ends from the sound; the raw times are not usable for cuts.
- Transcribing a cut again does **not** show a clipped word: the model fills in the missing end. Measured: cut 160 ms early, it noticed 7 of 64. The sound level at the cut does show it. `check` does both.
- `check` lists spelling differences as WORDS ("four" / "4", a name heard two ways). Same sound, not a problem.
- The model sometimes drops words before a long pause. `tools/sound` marks sound that has no words.
- You cannot hear. Tone, music and whether a joke lands are the user's call: ask them to listen.
- A transition cross-fades the sound of the two clips: over speech the words blur (`check` shows them as WORDS). Put transitions in pauses.
- The engine lives in the app, not in `tools/`: you can't change how it draws, only what `edit.json` asks of it. When it can't do something, say so to the user and do what you can with ffmpeg after `tools/render`.

## Making and changing tools

A tool is one executable file in `tools/`. Copy the first lines of an existing one (`uv` installs what is listed in `dependencies`). Rules:

- The first line of the docstring is what `tools/list` shows: say what it does and its arguments.
- Use `lib.py` for ffmpeg, the cache, sound levels, words and contact sheets. Add to it what two tools need.
- Print what the next step needs (times, boxes, paths), short. Fail with `lib.die("what to do")`.
- If you write the same throwaway script twice, make it a tool. Try it on a real file, then commit.

When the user corrects an edit, or something here proves wrong, change this skill in the same session: a rule under Judgement, or a line under What is known to be wrong. Keep it short.

ffmpeg, ffprobe and uv come with the app (`Orchestrator.app/Contents/Helpers/bin`; `lib._bin` finds them through `$ORCHESTRATOR_BIN`). That ffmpeg reads and writes local files only (no https), and has no x264 or other GPL filters (no `boxblur`: use `gblur`); encode H.264 with `h264_videotoolbox`. The words come from `orc video words AUDIO --out JSON` (Parakeet on this Mac, the model dictation uses), which `lib.words` calls.
