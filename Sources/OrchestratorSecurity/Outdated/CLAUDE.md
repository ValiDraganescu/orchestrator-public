# Outdated dependencies (CVE Watch)

Which dependencies of a project's main branch are behind their newest stable release, so they get upgraded early instead of when a CVE forces it. It reuses CVE Watch's inventory (main's report, read from git) and adds one thing: each package's latest release, asked from its own registry.

## Parts

| File | Holds |
|---|---|
| `PackageRegistries.swift` | `LatestRelease`, `PackageKey`, `PackageRegistryClient`: one request per package, `width` 6 at a time, through `HTTPFetching` (User-Agent `Orchestrator-CVE-Watch/1`), plus `git ls-remote` through `ToolRunner` for SwiftPM. A failure is a row with `error`, never a throw. Pure parsers per registry (below) |
| `OutdatedPackage.swift` | `UpdateKind` (major / minor / patch; a `0.x` minor and a Go `/vN` move count as major), `OutdatedPackage`, `OutdatedReport`, `Outdated.isTracked` / `report` / `kind` |
| `UpgradeBrief.swift` | the Upgrade with agent first prompt and the Copy for agent text: fresh worktree from main (`FixBrief.Target`), `cve_check_package` before each bump, majors read their migration guides, build + tests, `cve_check_changes`, a pull request back |
| `../SecurityDatabase+Releases.swift` | `package_releases` (schema v5, additive table): `putRelease` keeps the last known `latest` when a read fails; `outdatedReport(scope:)` = inventory ⋈ releases ⋈ open findings |
| `../Engine/SecurityEngine+Releases.swift` | `releasesPass` (the `releases` loop, `FeedSource.releases`), `checkReleases(scope:force:)` (after every checkout rescan for packages never asked; Check now and `cve_outdated refresh` with `force`), release alerts, `startUpgrade` |
| `../Engine/SecurityStore+Outdated.swift` | `outdated(projectID:mainCheckout:)`, `checkReleases`, `upgradeBrief`, `startUpgrade` |
| `../SecurityControlHandlers+Outdated.swift` | `cve_outdated { kind?, package?, limit?, refresh? }` (tool text in `Sources/orc/SecurityTools.swift`) |

App side: `Views/Projects/Library/Security/ProjectOutdatedTable.swift` (the Outdated mode of Project ▸ Library ▸ Security), the Outdated tile, `SecurityActions.copyUpgrade / upgradeWithAgent / checkReleases`, `SecurityAgentLauncher.launchUpgrade` (same spawn as a fix agent, `exactName: false`), `SecurityAlertDelivery.deliverReleases` (click → `SecurityReveal.revealOutdatedFromAnywhere`), Settings ▸ Security (Package registries source row, New releases alert picker).

## Rules

- **Tracked = a direct dependency** (the one a bump changes) in npm, PyPI, crates.io, Go, RubyGems or Packagist, **plus every SwiftPM pin** (Package.resolved has no manifest, so nothing there reads as direct). Versions that aren't versions (`link:`, `workspace:`, `file:`, git hashes) and Go's `stdlib` / `toolchain` are skipped. Distro packages, images, Nix and Homebrew are not checked: they move with a base image or the distro.
- **Only starred projects are checked on a schedule** (`settings.releases`, 12 h); the answers are shared by every project (`package_releases` is keyed by `(ecosystem, name)`). A project that isn't starred gets its packages checked when it is rescanned (only the ones never asked) and on Check now.
- **Nothing is stored per project**: the report is computed at read time, so an upgrade merged to main disappears from Outdated on main's next rescan with nothing to close.
- **Alerts**: a pass compares each new `latest` with the stored one; when it moved and a starred project's main still installs an older version, one Mac notification per project per pass, filtered by `ReleaseAlertLevel` on the release's own step (old latest → new latest), default `.minor`. The first answer for a package never alerts.
- **A pass where every read failed** is the network: the feed chip shows the error and the next pass comes within an hour.

## The registries (checked live 2026-11-23)

| Ecosystem | Request | Latest | Date |
|---|---|---|---|
| npm | `registry.npmjs.org/<name, / as %2F>/latest` | `version` (the `latest` dist-tag) | none (only in the full packument) |
| PyPI | `pypi.org/pypi/<name>/json` | `info.version` (newest non-pre-release) | earliest `urls[].upload_time_iso_8601` |
| crates.io | `crates.io/api/v1/crates/<name>` (needs a User-Agent) | `crate.max_stable_version` | `versions[num == latest].created_at` (microseconds) |
| Go | `proxy.golang.org/<path, Upper → !lower>/@latest` | `Version`, then `<path>/v{N+1}/@latest` while it answers (404 = none): the new major is another module (`moved_to`) | `Time` |
| RubyGems | `rubygems.org/api/v1/versions/<name>/latest.json` | `version` (`"unknown"` = no such gem) | none |
| Packagist | `repo.packagist.org/p2/<vendor/name>.json` | first entry whose `version_normalized` has no `-` (tagged releases, newest first; dev branches are in `~dev.json`) | `time` |
| SwiftPM | `git ls-remote --tags --refs <url>` | highest all-numeric `x.y[.z]` tag, leading `v` dropped | none |
