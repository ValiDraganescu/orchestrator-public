# Tracked issues (an agent's own issue list)

The issues one agent identified in its conversation, kept on its terminal and shown in the **Issues** tool window at the right of that terminal (`Sources/Orchestrator/Views/Projects/ToolWindows/CLAUDE.md`). The user asks the agent to "track the issues" and the agent files them here through MCP tools, then keeps each one's status current. Not the project docs' Issues tracker (`project-docs/issues/`, `OrchestratorProjectDocs`): these belong to one terminal and go away with it.

## Model

- `TrackedIssue` (`TrackedIssue.swift`): `number` (`#n`, what the agent and the user call it; one past the terminal's high water, so a removed issue's number is never reused), `title`, `detail?`, `location?` (`path/file.swift:42`, a screen…), `note?` (what was decided, how it was fixed), `status`, `createdAt`, `updatedAt`. The decoder is tolerant: an unknown status reads as `new`.
- `TrackedIssueStatus`: `new` (found), `discussed` (talked through with the user), `in_progress` (being worked on; Swift `.inProgress`), `done` (fixed or closed). The tools also read `in progress`, `in-progress` and `inProgress` as `in_progress`.
- `TerminalSession.trackedIssues` + `trackedIssueHighWater`, persisted on `PersistedSessionV5.trackedIssues` / `trackedIssueHighWater` (additive optionals, nil = none / the highest number in the list). They survive a relaunch; closing the terminal drops them.
- Every edit goes through `TerminalStore+TrackedIssues.swift` (`addTrackedIssue`, `updateTrackedIssue` with a `TrackedIssueChange`, `removeTrackedIssue`, `clearDoneTrackedIssues`), which saves. Text is trimmed; an empty string clears an optional field.

## Tools (`ControlServer+TrackedIssues.swift`, MCP in `Sources/orc/MCP.swift`)

The control commands and the MCP tools have the same names; `orc mcp` passes every argument through with `from` = the caller and the app checks them.

| Tool | Takes | Does |
|---|---|---|
| `tracked_issue_add` | `title` (+ `detail`, `location`, `status`) or `issues: [{title, detail?, location?, status?}]` | adds; a bad row adds nothing. The answer carries `added: [numbers]` |
| `tracked_issue_update` | `number` or `numbers`, and `status`, `note`, `title`, `detail`, `location` | changes them; several numbers take only `status` / `note` |
| `tracked_issues` | `status?` | reads the list |
| `tracked_issue_remove` | `number` or `numbers` | removes |

- Every one takes `terminal` (UUID, title or `name:<8hex>`, resolved like `queue_prompt`; omitted: the caller) and answers with the whole list (`issues`, `counts` per status, `terminal`). The target must be an agent terminal of the caller's project.
- An unknown argument, an unknown status or a number the terminal doesn't have is refused with an error that says what the tool takes, never dropped (the `queue_prompt` lesson). A number may come as `3`, `"3"` or `"#3"`.
- The MCP server's instructions (`skillInstructions`) and the tools' descriptions tell the agent to use them when the user asks it to track issues.

No automated tests (root `CLAUDE.md` → Rules): check a change in Orchestrator Lab.
