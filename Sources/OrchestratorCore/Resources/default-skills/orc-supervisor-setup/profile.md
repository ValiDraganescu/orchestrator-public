# The profile: `project.md`

One file in the project's docs folder (`docs_info` → `profile_path`). The `orc-supervisor` skill points at it by section name, so keep the names and the order below. Every section is present; a section with nothing to say reads "None" and, where it matters, what follows from that.

## Front matter

Read by the Orchestrator app, not by agents. Paths are relative to the main checkout. Leave a key out when the project has no such thing.

```
---
tokens: <the CSS file with the product's design tokens>
serve: [<folders design pages may load files from>]
tree: <a JavaScript module that lists the product's pages by entry point>
---
```

- `tokens`: design pages and the Features tool window use it for their colours and type. Without it they use the app's default tokens.
- `serve`: needed only when design pages load shared files (fonts, images, scripts) from the repo.
- `tree`: feeds the Project tree tool window and `docs_project_tree`. Leave it out for a product without pages.

## Sections

Questions marked **always ask** are put to the user even when the repo seems to answer them.

### Product

- What the product is, in two lines, and its parts (apps, services, packages) with their folders.
- Who uses it: each kind of user, in the words the product uses for them.
- The reach of a feature: the levels a setting or a screen can apply to, and who can override whom.
- What must stay separated from what (customers, accounts, workspaces), or "one user, nothing to isolate".
- Worst-case data: the longest names, the largest lists, the empty case, the languages.
- Sample data: what the examples in designs and tests should look like, and what they must never contain.

### Platform

- What kind of thing this is (a web app, a native app, a command-line tool, a library, a service) and what it runs on.
- The platform limits a design can run into, worth checking before building on them (limits of the database, the host, the operating system, a vendor's API).
- Parts that are frozen or not supported, which no feature may touch.

### Branches and merging

- The base branch features start from and return to.
- The name of a feature's branch (`feat/<feature>` unless the project has another habit).
- **Always ask**: how code reaches the base branch: a pull request the user approves, a pull request the supervisor merges itself, or a local merge with no pull request.
- **Always ask**: whether the supervisor may push, and when (never without asking, feature branches only, anything).
- **Always ask**: whether finished work is committed without asking.
- What a merge must carry (a release file, a version bump, a changelog line), or nothing.

### Gate

- The command or commands that must pass before any merge, where to run them, and the exact line that means success.
- What the gate does not check, so nobody takes a pass for more than it is.
- Stale-build traps: what makes a check pass or fail for the wrong reason, and how to clear it.
- **Always ask**: whether the supervisor writes automated tests, and which kinds (unit, integration, end to end). "None" means it writes none ([tests.md](../orc-supervisor/tests.md) then doesn't apply).
- What each slice gets while it is built (type checks, the tests of what it changed): fast checks, not the full gate.
- What the run before a merge adds on top (a full run, a production build), and what must be stopped first.

### Release

- What reaching the base branch sets off (nothing, a deploy, a build).
- **Always ask**: the release command, and who runs it: the supervisor, or only the user. When only the user, the supervisor stops at "ready to release" and says so.
- What a release needs written (notes, versions, tags) and who writes it.
- What to watch after releasing, and what never to retry in a loop.

### Test environment

- Where a release is tried before or after it reaches users, or "None: the last check is each slice's check and the gate before the merge".
- **Always ask**: what the supervisor may do there without asking (deploy, change settings, create data, send traffic), and what stays the user's.
- How test data is marked and removed.
- What only a person can do there (a sign-in, a payment).

### Local development

- How to run each part locally, with its address.
- What must never run at the same time, and what works only in a built or deployed version.
- The tools and versions the project expects, and the package manager.

### Screens

- Whether the product has screens. When it has none: "None", and the skill's design and screenshot steps apply only to the feature's own docs pages.
- How a screenshot of a real product screen is taken (the tool, against what).
- The sizes to check, the themes (light, dark), and the languages, with the one that runs longest.
- Where the product's screens are listed, when they are.

### Security

- The trust boundaries: who is signed in as what, and what each may reach.
- Where untrusted input ends up (a query, a page, a shell, a file path, a model's prompt).
- Where secrets live, and how a new one is added.
- The abuse the product must expect (cost, spam, scraping), or "one trusted user".

### Paid services

- **Always ask**: every service that costs money per use, and whether an agent may ever call it for real. The default is no: tests stub it, and a real run is something the user is asked to do, with its rough cost.
- How the tests are kept from calling them.

### Design system

- Where the tokens, shared components and their specimen are, and the rules for using them.
- The lint or check that enforces it.
- The skill to run for a design request.
- How a design page relates to the product: the same stack (the page is close to the real screen) or a sketch of a screen built in something else, and how the built screen is then compared with it.
- Where a new pattern must land before a feature uses it.
- **Always ask**: NEW badges, `on` or `off`: whether design screens mark every element a feature adds with a `NEW` badge. Record it as its own line, `- **NEW badges**: on` or `- **NEW badges**: off`. The default is off.

### Hard rules

- **Always ask**: what no agent may ever do in this project (restart something, delete something, touch a system, run a command), each with its reason. They bind the supervisor in every step.

### Other docs

- What the project keeps outside the docs folder (architecture notes, decision records, instructions beside the code), and which wins when two places could hold the same fact.
