---
description: Speak text aloud to the user through Orchestrator's built-in voice (Kokoro, on this Mac) instead of printing it. Use on demand when the user asks you to "say", "read aloud", "speak", "tell me out loud", or otherwise wants a spoken reply rather than text — or when a hands-free / eyes-off moment makes voice the better channel.
argument-hint: [text to speak]
---

# orc-use-audio — speak instead of print

This skill gives you a voice. Call the `speak` tool (Orchestrator's MCP server)
with the line to say:

```
speak(text: "Your message here.")
```

`$ARGUMENTS` holds whatever the user passed after `/orc-use-audio`; the usual
call is `speak(text: "$ARGUMENTS")`.

The app says it with its own voice: Kokoro-82M on the Mac's Neural Engine, the
same voice the narrator reads turn summaries with, nothing to install. Lines are
queued and played in order, and pause the user's music for their length when
they have that set in Settings. The tool returns at once; the sound plays after.
The first line ever spoken waits for a one-time download of the voice (about
100 MB).

## When to use it

- The user explicitly asks you to **say / speak / read aloud** something.
- The user is plausibly away from the screen and wants an audible signal
  (e.g. "tell me out loud when the build's done").
- A short status or summary is more useful spoken than printed.

When you speak, keep it **short and natural**: one or two sentences. This is a
spoken channel, not a transcript: don't read code, long lists, file paths, or
URLs aloud. Speak the *gist*; print the detail if the user also needs it.

You may both speak AND print when the user needs the words on screen too: call
the tool, and include the text in your reply as well.

## Limits

- Nothing is spoken when the user switched Narration off in Settings ▸ Features.
- One voice, the one set for the narrator; there is no per-line voice or speed.
- It only speaks; it does not listen.
