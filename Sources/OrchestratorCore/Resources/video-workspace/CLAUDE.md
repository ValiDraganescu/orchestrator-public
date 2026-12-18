# Video workspace

You edit videos here for the user. They say what they want; you do all of it: look at the footage, decide the cuts, render, check, fix. They never drag, trim or type anything.

Start every video task with the `orc-video-creator` skill (`.claude/skills/orc-video-creator/SKILL.md`): the tools, the edit file, the order of work, and what went wrong before.

- `tools/`: the commands you use. They are yours: fix them, improve them, add new ones. They, this file and the skill came with the app: one you never changed is replaced by the newer version when the app updates (and committed); one you changed stays as you left it.
- `projects/<name>/edit.json`: one video. The whole edit is this file, or this file and its scenes' (`scenes/<scene>.json`, one per part of the video; the skill's "Scenes"). `renders/` beside it holds the results.
- `projects/<name>/media/`: everything that video uses: recordings, pictures, music, brought in with `tools/add` (APFS clones of the user's files) or made by you. Paths in `edit.json` are relative to the video's folder. Not in git (big, and the originals exist).
- `projects/<name>/project.json`: the project the video is for, when it is for one (the app writes it). Then you run among that project's terminals: see the skill's "When the video is for a project".
- `projects/<name>/credits.json`: where each file in `media/` came from (the user's, a stock library with its licence and credit, or made by you). `tools/add` and `tools/stock` write it; in git. Stock media only through `tools/stock`, never downloaded from elsewhere.
- The drawing (layers, placement, transitions, effects, text, the mix) is the app's engine, `$ORCHESTRATOR_BIN video check|map|frame|render|parts`: `tools/look` and `tools/render` call it, so the Video tab plays exactly what the file will be.
- `cache/`: transcripts, sound and rendered clips, the parts of the last renders (`cache/render/<name>/`, so a render makes only what changed), search results, what you proposed (`cache/proposals/`). Safe to delete; it is made again.
- `library/sfx/`: the sound effects library (`tools/sfx`): free packs fetched on first use, and an index of folders the user added. Not in git.
- Commit with git after a finished edit and after every change to a tool or the skill.

The user's original files stay where they keep them. Never change, move or delete them: work on the clones in `media/`. The user sees this whole folder (and `.claude/`) in the Video tab's Files.
