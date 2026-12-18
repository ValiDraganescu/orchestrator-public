# The feature folder and the Features tool window

Each feature's shared memory is its folder, `<docs>/features/<feature>/` (`<docs>` is `docs_info` → `path`). The Orchestrator app shows every folder in the Features tool window: features in a list, the selected feature's tabs beside it. It reads the files as they are on disk, so the user watches the feature as you write it. There is nothing to start and nothing to commit: edit the files in place, and the app commits them.

## Start a feature

`docs_feature_create { feature, title, summary }` copies the template into `<docs>/features/<feature>/` and never overwrites a file, so it also fills in the missing files of an older folder. `docs_feature_list` lists the features there are. Then `docs_feature_claim { feature }` (SKILL.md, step 1).

## Files and tabs

| Tab | File | What it holds |
|---|---|---|
| Feature information | `feature.md` | Title (its `#` heading names the feature in the list), summary, branch, `**Started**: YYYY-MM-DD HH:MM` (the list is newest first), `**Status**` (Discovery, Design, Approval, Building, Review or Done), reach, Done when, Plan, out of scope. |
| Design | `design/NN-<surface>-<screen>.html` | One working mock per real screen. `NN` sets the order. |
| How it works | `how-it-works.html` | One figure per question a reader would ask. |
| Decisions | `decisions.md` | `## D1: <question>` blocks, newest first. |
| Security | `security.md` | One table row per threat: area, threat, mitigation, known limit. |
| Resolved issues | `resolved-issues.md` | One `## <id>: <title>` thread per issue, open threads first. |

Every other `.md` file in the folder (`spike.md`, `qa-report.md`, `edge-cases.md`) shows as an extra tab after these. A feature has no `contract.md` and no `tasks.md` (SKILL.md → "Build what the feature needs, nothing more"); an older folder that has them shows them as tabs, and they are not kept up. Screenshots live in `shots/`. `comments.json` belongs to the app: never edit it.

Pointers: tell the user where to look as "the Features tool window ▸ <feature> ▸ <tab>", plus the heading's ID (`D4`, `csv-timeout`). A heading that starts with `<ID>: ` anchors at the ID in lower case (`## D4: …` → `d4`), so renaming a title keeps its links. Relative links between the folder's `.md` files open the right tab.

## Status

The list marks a feature Done when its `**Status**` line starts with `Done`; any other status counts as in progress. Set the status at each step: `Approval` while the plan and the design wait for the user (SKILL.md → "The approval gate"), `Building` only once they approve. Set `Done` once the feature is merged and released and its last check passed ([ship.md](ship.md), step 4).

## Design screens

Each screen is a self-contained HTML file built from the template's `design/01-screen.html`. It links `app/tokens.css` and `app/page.css` relative to the docs root (from `features/<f>/design/01-x.html` that is `../../../app/page.css`). The app serves those: `tokens.css` is the profile's `tokens` file, or a default. They are not files on disk, so a page opened in your own browser is unstyled: look at a docs page with `docs_page_shot` (below), never a browser. The page sets what the tokens need (`project.md` → Design system), so it uses the real tokens in light and dark.

- The real header, tabs, filters, tables, dialogs, toasts and empty states, all clickable, with state that responds: filters filter, pagers page, dialogs open and confirm.
- When two surfaces share a screen, they share its code: put it in `design/shared.js` and load it from both screens.
- **NEW badges** are a per-project setting: `project.md` → Design system → NEW badges. When it says `on`, `<span class="new">NEW</span>` marks every element the feature adds. When it says `off`, or the profile doesn't say, add no badge.
- An info tooltip explains each caveat a user would ask about.
- Only purpose tokens; no colour literals.

## How it works

`how-it-works.html` loads `app/diagram.js` the same way (`DEFS`, `box`, `arrow`, `lbl`) and renders the `FIGURES` array: `{ q, lead, svg, caption }`. Load `artifact-diagramming` before drawing a figure, when that skill is available; its diagram rules apply here too.

## Done when

The feature's definition of done: a `## Done when` section in `feature.md`, written at the end of step 3 and read by the user before the build starts.

- **Results the user can check for themselves**, one line each: what they can do, see or rely on once the feature is built. Not tasks, tests, files or functions.
- **5–10 lines**, each one something the user would notice if it were missing. The edge that matters goes in its own line: the empty case, the narrowest screen, the permission refused, the other app that must keep working.
- **A checkbox per line**: `- [ ] <result>`. The check of the slice that shows a line ([verify.md](verify.md)) ticks it (a line no slice showed gets one check of its own at the end). It ticks the line (`- [x]`) only with its evidence in `qa-report.md`: a screenshot, a command's output or a click-through.
- **A change of scope changes the list**: a user's overrule or a cut decision adds, edits or removes a line in the same pass, so the list never promises what the feature no longer does.

## Plan

What the user approves about the build, next to the Done when list: a `## Plan` section in `feature.md`, written at the end of step 3.

- **The slices, in order**, one line each: its goal (a screen, a flow, a part of the system), what it stands on, and the spike first when platform behaviour is unverified. Not files, functions or 3–15 minute tasks.
- **Kept up**: a slice added, merged or cut during the build changes its line. After approval that is your decision; it doesn't go back to the user.

## Decisions and security

- **Decisions**: every decision you make, with Choice, Why, Instead and When. IDs never change or get reused.
- **Security**: every new entry point, stored field and call across a boundary.

## Resolved issues are threads

Each issue is one `##` block: a question you hit, a finding from your check, a platform fact, an out-of-scope finding, or the user's comment, question or overrule.

- The heading is `## <id>: <title>`, where `<id>` is kebab-case and never changes.
- Under it, `**From** <Supervisor or User> · **Status** Open`. `From` is who raised it; the status becomes `Resolved` once the issue is settled.
- Each message is `**<who>** (<supervisor | user>) · <YYYY-MM-DD HH:MM> · <optional tag>` followed by its paragraphs, oldest first. Write each message as its author would say it.

Visuals go on the message that carries the change:

| The issue changes | Visual |
|---|---|
| A screen the user sees | A `Before | After` table of `shots/before-<screen>.png` and `shots/after-<screen>.png`, then a list of what changed. |
| A design screen | The same table, with screenshots of the old and new design screen (`docs_page_shot` with `output: features/<feature>/shots/before-<screen>.png`, then `after-<screen>.png`). |
| A workflow, data flow, retry logic, state or a limit | A figure added to `how-it-works.html`, linked from the message, or an inline `<svg>` that uses only `var(--color-…)` tokens. |

Any thread about UI carries before and after screenshots, and any thread about a workflow carries a diagram when the text alone would leave a reader guessing. Keep screenshots to the widest size in `project.md` → Screens. `shots/` is git-ignored: screenshots stay on the machine that took them.

## The user's feedback

The user steers in chat or with **comments** in the Features tool window: they click any heading, paragraph, table row or element of a design screen, and type.

- After `docs_feature_claim`, each new comment reaches you as a channel `task` message, at every step. The claim returns the comments still open; `docs_comments { feature, open_only: true }` lists them again with what they point at.
- For each piece of feedback, whatever the channel: act on it (a question gets an answer; an overrule becomes a new decision and, when code must change, the change), then record it as a thread message with role `user` in their words, followed by your answer. When work is still running, the thread stays Open and you add the outcome later.
- Answer a comment where the user left it: `docs_comment_reply { feature, id, text, resolve: true }`, the text being one line and where to look. Leave `resolve` out while work is still running.
- In chat, answer in one line plus the place (the Features tool window ▸ <feature> ▸ Resolved issues, `<id>`).

## Sample data

- One seeded, deterministic fixture in `design/shared.js` feeds every screen. The same number reads the same on every screen and after every reload.
- The volume matches the product at its busiest (`project.md` → Product, worst-case data): enough rows to page through, the longest names, every status, and the empty case.
- The content fits the product's users as `project.md` → Product describes them.

## Upkeep

- Update the files on every state change: a check finds something, a decision lands, a thread gets a message.
- After changing a design screen or `how-it-works.html`, check it at each size and theme in `project.md` → Screens, and fix what is off.

## Screenshots

Two kinds of page, two ways to shoot them:

- **A docs page** (a design screen, `how-it-works.html`, any `.md` in the docs folder): `docs_page_shot { path, width?, theme?, full_page?, output? }`. `path` is relative to `<docs>` (`features/<feature>/design/01-settings-profile.html`). The app draws the page as the Features tool window shows it, with the tokens and `page.css`, and returns the picture; nothing appears on the user's screen. `width` defaults to 1440 (320 to 2560), `theme` is `light` or `dark`, `full_page: false` gives the first screen only. A feature's page is saved to `<docs>/features/<feature>/shots/<page>-<width>-<theme>.png`; name another file with `output` (`features/<feature>/shots/before-<screen>.png`).
- **A product screen** (the real product): the way `project.md` → Screens says, saved to the same `shots/` folder. `docs_page_shot` draws docs pages only.

The screenshot pass of a docs page is one call per size and theme in `project.md` → Screens (1440, 1280 and 390 px, each in light and dark, when it names none). Look at every picture it returns.
