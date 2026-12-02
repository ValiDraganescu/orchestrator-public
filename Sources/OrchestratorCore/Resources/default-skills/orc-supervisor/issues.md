# The Issues tracker

Read this only when the user asks you to file, update or close an issue in the tracker. Otherwise you never read, write or plan for it: what a feature finds is fixed in the feature or stays an open thread in its own `resolved-issues.md`.

The Issues tracker, `<docs>/issues/`, holds what the user files there or asks you to. It is not a feature folder: Library ▸ Issues shows the open rows (`tasks.md`), filtered by tag, and the archive (`tasks-archive.md`); a row opens its thread. Read it with `docs_issues { tags?, q?, archive?, limit? }` (within a tag group OR, across groups AND: `severity:major,topic:security`) and `docs_issue_thread { id }`. Write it as plain file edits.

- **What goes in**: what the user asks you to file, as they describe it.
- **Each finding is two entries**, written together:
  - A thread in its `resolved-issues.md`: `## <id>: <title>`, `**From** <Supervisor or User> · **Status** Open`, then one supervisor message headed `<severity> · <area> · from <feature>` with what it is and where (file and line), a **Suggested fix** line and a **Done when** line.
  - A row in its `tasks.md`: `| To do | **<id>** · <title> (<severity>, <area>) | — | <feature> | <done when> | <tags> |`, placed by severity, with the summary line's counts updated.
- **Tags**, in the row's last column, each in backticks: exactly one `severity:` (major, minor, note, question) and one `effort:` (easy, medium, hard), at least one `system:` and one `type:`, an optional `topic:`, and the flag `needs-clarification` when the user must decide first (always on a Question). The vocabulary and its definitions are in the tracker's `README.md`; add a value there before using it.
- **Severity**: Major (it can hurt a user or a release), Minor (a defect with a workaround), Note (a known limit or a clean-up), Question (it waits for the user).
- **Closing**: when a finding's "Done when" holds, add the outcome to its thread, set it Resolved and its row Done. Move the Done row from `tasks.md` to the end of the table in `tasks-archive.md` and update both files' counts: `tasks.md` lists open findings only, and its summary line still counts the archived ones. A finding that grows into a feature moves to that feature's folder, with a link left in the tracker.
