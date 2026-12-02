# I gave my AI agent a voice, and it cost me about 100 lines of code

Most "AI can talk now" demos send your text off to a cloud API, charge you per character, and add a little network delay you feel every time. I wanted the opposite. **A voice that runs entirely on my own machine, costs nothing per word, and that the agent decides to use on its own.**

So I gave Claude one. Here's how I did it, and why the part that surprised me wasn't the talking. It was how little work it took.

## The narrator I had wasn't good enough

This is part of **Orchestrator**, a personal macOS tool I built for managing my projects and my Claude Code agents in a native, meaningful way. It hosts a tree of Claude Code terminals, lets agents talk to each other, tracks PRDs and tasks, and generally treats agent work as a first-class thing the OS understands rather than a tab in a browser.

I built it for myself, on purpose. There was an era of the Personal Computer; I think we're now in the era of **Personal Software**, tools shaped to one person's exact way of working, built by that person, because the cost of building them has collapsed. Orchestrator is mine. This voice skill is a small piece of it.

> **[IMAGE PLACEHOLDER — drop the Orchestrator screenshot here.]**
> Suggested caption: *Orchestrator — the `audio` session that built this very skill, mid-commit. The sidebar tree of projects, terminals, and agent Team members is the app.*

Orchestrator already knew how to speak. It read out a summary at the end of each turn, which is handy when you're watching a long task run from across the room.

But it was just a setting. On or off, one preselected voice, fired on a fixed trigger. **The agent had no say in it.** It couldn't decide that this status was worth saying aloud while that one wasn't.

What I actually wanted was a capability the agent owns. Something Claude reaches for on its own, the same way it decides to run a test or open a file. **Speaking should be a tool the agent picks up, not a switch I flip.**

## Why local, and why this particular model

The model is **Kokoro-82M**, run through mlx-audio, an inference library built for Apple Silicon. Three things sold me:

- **It runs on the Mac's GPU.** mlx-audio uses Apple's MLX framework, so there's no CUDA to install and no container to spin up. The work happens on hardware that's already sitting in the laptop.
- **It's small and quick.** 82 million parameters and about 325 MB of weights, downloaded once. After that it's two or three seconds from text to sound, in a warm natural voice, with 54 of them to choose from.
- **It's free to run.** No API key, nothing metered, no rate limit to bump into.

Earlier that same day I'd looked at an 8-billion-parameter TTS model. The output was gorgeous. But it turns off Apple's Metal backend, so on a Mac it falls back to the CPU and takes minutes per clip. **For an on-demand "say this to me" feature, a model a hundred times smaller that runs on the GPU wins easily.** When the whole point is feeling instant, small and quick beats big and slow.

## The skill is almost embarrassingly small

In Claude Code, a skill is just a folder: an instruction file that tells the agent when and how to use it, plus whatever helpers it needs. This one is that file and a single shell script. The agent speaks by running one line.

>     bash ./say.sh "Build's green, tests pass, you're clear to ship."

That's the entire interface. The script synthesises the line and plays it. **The call blocks until playback finishes,** so when it returns, the agent knows you've actually heard the thing. That matters when its next step depends on you having heard it.

## The one subtlety: which side of the pipe streams

**The audio streams out.** A longer passage gets synthesised in roughly two-second segments and plays as each one lands, so you hear the first sentence while the third is still being made. Time to first sound stays low even for a whole paragraph.

**The text can't stream in, though.** The model reads its input in one shot, and honestly that's the right call, because the prosody (the rise and fall, the pauses) needs a complete clause to come out sounding natural. So the flow goes one way: the agent writes the full line, hands it over, and the model streams the audio back. The streaming sits on the correct side of the pipe.

## No config, because the agent chooses per sentence

Nothing gets set up ahead of time. Every knob is an override on the call itself.

>     ORC_AUDIO_VOICE=bm_george bash ./say.sh "A British voice this time."
>     ORC_AUDIO_SPEED=1.15 bash ./say.sh "And a little faster."

Voice, speed, even which model, all picked per line, by the agent, in the moment. **Nothing is preselected because the agent is the one doing the selecting.** The instructions even try to teach a bit of taste: keep it to a sentence or two, say the gist, and don't read code or URLs out loud. Speech is a different channel than the screen.

## What it deliberately doesn't do yet

- **It won't duck your other audio.** If Spotify is going, the voice talks right over it. Pausing other apps means sending a system media-key event, which a plain script can't do without extra permissions. I'll get to it.
- **It doesn't listen, and it doesn't need to.** Claude Code already has ears. The built-in `/voice` command transcribes your speech straight into the prompt, so that side was handled. The missing half was the talking, which is the half this skill adds. One caveat worth knowing: `/voice` ships your audio off to the cloud to transcribe, while this skill keeps the talking fully local. A local mic-to-text skill would be the move if you want both directions offline.

## The real takeaway

The interesting part here isn't the text-to-speech. It's the price.

Giving an agent a brand-new output channel came down to a script and a file explaining when to use it. The model is local, free, and fast enough to feel immediate. The whole capability is maybe a hundred lines of code and prose.

That's the shift I keep chewing on. When the model runs on hardware you already own, and the framework lets you hand the agent a new tool by dropping one folder in place, **adding to what an AI can do stops being a project and turns into an afternoon.**

So here's my actual question for you: if it were this cheap, what's the first capability you'd hand your own agent? Reply and tell me. I want to know.
