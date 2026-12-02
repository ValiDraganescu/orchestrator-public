# The Era of Personal Software

> **Formatting note for X:** The one shell command below is written here as an indented blockquote line. In the X composer it reads fine as-is; if you want it to look like a real code block, use **Insert → Code** and paste it in (X Articles do have a Code block, despite the old "no code blocks" warning). Suggested **header image:** a screenshot of your own tool. Orchestrator mid-build, the sidebar tree of projects and agents visible. The strongest header here is the software the article is about, building itself.

Yesterday I wanted my AI agent to be able to talk. Not through a cloud API, not behind a subscription. A real voice, running on my own laptop, that the agent reaches for on its own.

I had it working that afternoon. Nobody to ask, nobody to convince.

What stuck with me afterward wasn't the talking. It was how ordinary it felt. A thing I wanted, built for exactly one user (me) in the time it takes to watch a movie.

**The Personal Computer made the hardware yours. We're now in the era of Personal Software, where the tools themselves become yours.**

## What "personal" actually means here

Be careful with the word, because it's easy to hear the wrong thing.

This isn't indie software you sell to a small audience. It's not no-code. It's not a weekend project you're hoping turns into a startup.

Personal software is built by you, for an audience of one. It's shaped to your exact way of working, and it was never meant to ship to a market at all.

That last part is the whole point. For decades, software had to serve a lot of people to be worth building. Generality was the tax you paid for distribution. Every feature bent a little away from what you needed so it could fit a thousand other people too.

**Personal software doesn't have to be general, because it only has to work for you.**

## Why now: the cost of building collapsed

We've been chipping at this barrier for years. Spreadsheets let you build logic without a programmer. Scripting let you automate the boring parts. No-code tools let you wire up apps by dragging boxes around.

Every one of those raised the floor. But they all kept a ceiling. The moment your need got a little weird (and personal needs are always a little weird) you hit a wall the tool couldn't get past.

An AI agent doesn't just raise the floor. It takes out the ceiling. It writes real code, fixes it when it breaks, and does the dull plumbing that used to eat a whole weekend.

So let me be clear about its role. The agent is the enabler, not the point. Nobody's life gets better because an AI wrote some code. It gets better because of what you can now make.

And what you can make is the specific, awkward, one-person-shaped tool you'd never find on any market. No market was ever big enough to justify it.

**When building costs an afternoon, you stop hunting for the app that almost fits and just build the one that does.**

## What it feels like in practice

Easier to show you, with the thing I actually built.

I have a macOS app I made for myself called Orchestrator. It runs my projects and my AI coding agents: a tree of terminals, agents that talk to each other, my tasks and specs, all of it native to the desktop instead of buried in browser tabs. It isn't a product. It's a personal instrument, tuned to how I work and nobody else.

The voice was a tiny piece of it. I wanted the agent to say something instead of printing it. Out loud, while I'm across the room. So I gave it a way to speak in one line:

>     bash ./say.sh "Build's green, tests pass, you're clear to ship."

That runs a small, free, local speech model on the Mac's own GPU. Two or three seconds from text to sound. No API key, nothing metered.

Here's the tell. I didn't file a feature request with anyone, because there was no anyone. I wanted it, I built it, and by dinner it existed and was mine. Shaped to my workflow, not to a market's average.

**The gap between "I wish my software did this" and "my software does this" is shrinking to hours.**

## What this actually changes

Start with you. You stop renting tools that almost fit. Software stops being a finished product you adopt and becomes a material you shape, like a spreadsheet but with the ceiling gone.

Now look at the software business. A whole tier of "good enough, general-purpose" subscription apps exists only because building your own used to be too expensive. The moat was generality. Generality just got cheap.

Then there's taste. When anyone can build, what you build for yourself turns into a kind of expression. Your tools start to fit you the way your notes and your keyboard shortcuts already do. They pick up your fingerprints.

And there's a small irony in it. Mass-market software spent forty years optimizing for the average user. **Personal software optimizes for you, and there was never an "average user" anyway.**

## The honest catch

I won't oversell it. This isn't magic, and it still takes skill.

You have to know what you want, in detail, and you have to catch it when the thing that got built is wrong. The agent will build the wrong thing confidently and cheerfully. Judgment didn't get automated. If anything it counts for more now.

Personal software is also disposable on purpose. No support, no other users, no promise it still runs next year. That's not a bug, it's the deal. It's yours, so it only owes you anything. Just walk in knowing that.

**The scarce skill isn't writing the code anymore. It's knowing what's worth building for an audience of one.**

## So here's the turn

The Personal Computer put the machine on your desk. What's happening now puts the software in your hands. Not a product you pick off a shelf, but something you shape to fit.

You don't have to wait for someone else to build the tool you need. For more and more of what you do, you can just build it yourself, this week, for an audience of one.

So I'll ask you the thing I keep asking myself. **If your software could be exactly yours, what's the first thing you'd build?**

Reply and tell me. I actually want to know.
