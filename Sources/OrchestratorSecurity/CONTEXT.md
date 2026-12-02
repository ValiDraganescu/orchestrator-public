# OrchestratorSecurity (CVE Watch)

Near-real-time CVEs matched against every project's dependencies. Spec:
`docs/specs/cve-watch.md`. Types: `SecurityModel.swift`.

- **CVE record**: one CVE JSON 5 document as the CVE List publishes it (CNA + ADP containers). `CVESummary` holds the extracted columns.
- **Advisory**: an OSV / GHSA entry (`GHSA-…`, `GO-…`) with ecosystem ranges; `aliases` link it to CVE IDs.
- **Inventory**: the `InventoryItem`s of one scope (a project's main branch, stored under its main checkout's path, or This Mac).
- **Checkout**: the main checkout or one worktree of a project (`WorktreeScope`).
- **Main branch**: the project's pinned default branch at the commit last fetched from its remote (`origin/main`; the local branch without a remote). The project's one report is read from it with git (`MainBranchHead`).
- **Branch delta**: a checkout's dependency changes (working tree included) against where it forked from main: what they bring in (`introduced`) and which of main's findings they resolve (`CheckoutDelta`, never stored).
- **Finding**: one vulnerability × one package version × one scope (main's report or This Mac). `open`, `fixing` (an agent on it; `prURL` once its pull request is open), `fixed`, `ignored`, `mitigated`; `noFix` when no fixed version is known; `possible` when matched by name only.
- **Fix source**: where the fixed version came from (`FixSource`), precedence osv → ghsa → cnaRange → cnaSolutions → fieldReport (a hint, never closes a finding) → none.
- **Field report**: Grok's cited summary of what X and the web say about one CVE; one per CVE, shared by every project.
- **Watchlist**: terms matched against every new record for things outside lockfiles.
- **This Mac**: the scope for the Nix profile, Homebrew and local Docker images.
