# Databases — domain language

- **Connection**: one Postgres database of one project (host, port, database, user, how the password is found, SSL, optional SSH tunnel), labelled **Local**, **Staging** or **Prod**.
- **Write policy**: *read-only* (the server refuses writes) or *ask each time* (each write is dry-run and waits for approval). Never "always allow".
- **Agent access**: *off*, *read*, or *read + write* (each write asks). On Prod, agents only read.
- **Console**: a tab of SQL run against one connection by the operator.
- **Saved query**: a `.sql` file under the project's `.orchestrator/queries/`, with parameters (`:name` / `$1`) and **presets** (named sets of parameter values, kept outside the repo).
- **Inbox**: SQL an agent wrote for the operator to run by hand, from any chat; the only way an agent's change reaches Prod.
- **Write approval**: a pending write (an agent's `db_execute`, or the operator's own write on an *ask each time* connection) shown with its dry run, waiting for Run it / Deny.
- **Dry run**: the write run inside a transaction that is rolled back, to report what it would change.
- **Capture**: readings of a connection's statistics counters over a window (24 h by default); the difference between readings is what ran.
- **Finding**: one problem a capture or a structural check found, with evidence, where to look and SQL to re-check it. Findings never fix anything.
- **DB agent**: the bundled `orc-db` subagent with the `db_*` tools.
