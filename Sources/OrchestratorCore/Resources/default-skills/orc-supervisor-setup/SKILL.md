---
name: orc-supervisor-setup
description: Set up or update a project's supervisor profile, the one file that holds everything project-specific the orc-supervisor skill needs. Researches the repo, then interviews the user about what the repo cannot answer. Use when the user says set up the supervisor, when orc-supervisor finds no profile, or when the project's gate, release, branches or rules changed.
---

# Setting up the supervisor profile

The `orc-supervisor` skill is the same in every project. Everything it needs to know about this project is in one file, the **profile**: `project.md` in the project's docs folder. You write that file. A wrong line in it is followed by every supervisor afterwards, so a line is either backed by the repo, said by the user, or marked as not answered.

The profile's sections, and what each must answer, are in [profile.md](profile.md). Read it before step 1.

## 1. Find the profile

Call `docs_info`.

- When `state` is not `ready`, stop and tell the user to set the docs up in the Features tool window.
- When `profile_exists` is false, you are writing a new profile.
- When it is true, you are updating: read the file, keep what still holds, and go through the same steps for what is missing, marked `Not answered`, or contradicted by the repo.

Done when you know which of the two you are doing.

## 2. Research before asking

Read the repo for every section, and note where each fact came from:

- the README, `CLAUDE.md` and other agent instructions, and the docs they point at;
- the build, test and lint scripts, and what a contributor runs before merging;
- the CI and deploy workflows: what runs on a push, what deploys, to where;
- the branches and the last merges: is there a pull request for each, who merged it, what the branches are called;
- the design system: tokens, shared components, a specimen page, a lint;
- the agents, skills and tools the project already defines;
- the knowledge base (`docs_kb_search`), when it holds anything.

Draft each section from what you found. Leave out what you only suspect.

Done when every section of [profile.md](profile.md) has a draft or a list of the questions the repo did not answer.

## 3. Interview the user

Ask the user with AskUserQuestion, one section at a time, up to four questions per call.

- **Ask only what the repo cannot answer**, plus the questions [profile.md](profile.md) marks **always ask**: those decide what an agent may do without the user (merging, pushing, releasing, touching production, spending money), so a guess there is never good enough, even when the repo seems to say.
- **Offer what you found as the options.** Put the answer the repo suggests first and say where you saw it. The user picks, corrects, or types their own.
- **One fact per question.** "How does code reach main?" is a question; "tell me about your workflow" is not.
- **Take "none" as an answer.** A project with no test environment, no paid service or no screens is common; record it as none, with the consequence [profile.md](profile.md) names.
- When the user skips a question, record it as `Not answered: <the question>` and go on.
- When an answer contradicts the repo, say so once, and record the user's answer.

Done when every question is answered, declined, or settled by the repo.

## 4. Write the profile

Write `project.md` at `docs_info` → `profile_path`, as a plain file. The app commits it; never run git in that folder.

- The front matter and the sections come from [profile.md](profile.md), in its order, each section present even when its answer is "none".
- Write instructions, not a description: "Run `<command>`; success prints `<line>`", not "the project has tests".
- Name commands, paths and success lines exactly as they are in the repo. Run each command you record once, when it is safe to, and note the ones you could not run.
- Mark where a statement came from when it is not obvious: a path, or "the user, <date>".
- Never record a secret, a token or a password; record where it is kept.

Done when the file has every section and no statement you could not back.

## 5. Hand it over

Tell the user, in a few lines: where the file is, which sections came from the repo and which from them, and every `Not answered` line with what the supervisor will do without it (it stops and asks at that step). Then they can start a feature with `orc-supervisor`.

Done when the user has seen that summary.
