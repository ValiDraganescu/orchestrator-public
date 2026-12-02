# Issues

Open findings no feature owns, kept in one place until each is fixed or closed. The Orchestrator shows them in Library ▸ Issues: **New** is [tasks.md](tasks.md), **Archive** is [tasks-archive.md](tasks-archive.md), and a row opens its thread in [resolved-issues.md](resolved-issues.md).

## Tags

Every open row carries tags in its last column, each in backticks. A tag is `group:value`, or the flag `needs-clarification`. Each row has exactly one `severity:` and one `effort:` tag, and at least one `system:` and one `type:` tag. Add a new value here before using it.

| Group | Values | Meaning |
|---|---|---|
| `severity` | `major`, `minor`, `note`, `question` | **Major**: it can hurt a user or a release (a security hole, data loss, a wrong bill, a stuck state). **Minor**: a defect with a workaround. **Note**: a known limit or a clean-up. **Question**: it waits for the user. Matches the severity in the Task cell. |
| `effort` | `easy`, `medium`, `hard` | **easy**: one module; the fix and its test in under an hour. **medium**: several files, or a migration in one system; a few hours. **hard**: crosses systems, changes stored data or a contract between systems, or needs a design first. |
| flag | `needs-clarification` | Work can't start until the user decides something: a product, cost, legal or priority choice, or a fix with options to pick from. Every `severity:question` row has it. |
| `system` | `app`, `api`, `shared`, `ci`, `tooling`, `docs` | Where the fix lands; one or more. Replace `app` and `api` with this project's own systems (`project.md`); `tooling` is the scripts, the gate and the skills; `docs` is this docs folder. |
| `type` | `bug`, `architecture`, `repeated-code`, `complexity`, `hardcoded-config`, `missing-config`, `standards` | The kind of defect; one or more. |
| `topic` | `security`, `privacy`, `data-loss`, `cost`, `performance`, `ux`, `i18n` | Optional: what is at stake. |

**Filtering**: pick tags in Library ▸ Issues; an agent calls `docs_issues { tags: "severity:major,topic:security" }`. Within a group, tags combine with OR; across groups, with AND: `severity:major,severity:minor,system:api` is "Major or Minor, in the API".

## How it is kept

The files are edited in place in the docs folder (`docs_info` gives its path), never with git there: the Orchestrator commits them. An agent reads the tracker with `docs_issues` and `docs_issue_thread`. The rules are in the `orc-supervisor` skill's `docs.md` ("The Issues tracker").
