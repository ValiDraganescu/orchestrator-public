# Inventory (CVE Watch, spec §8 / §8b)

Everything that turns a checkout, or this Mac, into `[InventoryItem]` (`SecurityModel.swift`). Parsers are pure functions over file text (no I/O, no subprocess); the scanner, watcher and readers around them do the I/O, off main.

## Layout

| File | Holds |
|---|---|
| `InventoryTypes.swift` | `InventoryProblem`, `LockfileParseError`, `ParseContext` (the one place an item is built: `depPath` joined with ` › `), `LockfileKind` (file name → format, manifest names, ecosystem, FSEvents filter), `InventorySkips` |
| `Parsing/` | hand-rolled subsets, no dependencies: `IndentedBlockParser` (the YAML pnpm / berry / compose use + yarn v1's `key value`), `TOMLSubset` (Cargo / uv / poetry / pyproject), `JSONText` (`JSONSerialization` + bun's JSONC relaxations) |
| `Lockfiles/` | one parser per format + `ManifestDependencies` (`direct` from the manifest beside the lockfile) + `LockfileParsers.parse(kind:…)` dispatcher |
| `Docker/` | `DockerfileParser` (FROM, `--platform`, ARG defaults, stage aliases, heredocs), `ComposeFileParser` (`image:` / `build:`), `ImageReference`, `ImageOSParsers` (os-release → distro ecosystem, dpkg status, apk installed, `ImageOSInventory.items`), `RPMDatabase` (rpm header blobs from `rpmdb.sqlite` + its WAL, or Berkeley DB hash `Packages`), `TarReader`, `DockerImageReader` |
| `ThisMac/` | `NixStoreParser` + `NixInventory` (`nix-store -qR`), `HomebrewInfoParser` + `HomebrewInventory` (`brew info --json=v2 --installed`) |
| `ToolRunner.swift` | every subprocess: `LoggedProcess` (Core, made public for this) with stdout captured to a file under `<App Support>/security/logs`, unique per run (concurrent runs once shared a millisecond-stamped file and read each other's output: a lockfile vanished from a delta's base and all its packages read as brought in, `ToolRunnerTests`); a successful run's log is deleted, a failure's kept; executables located by probing well-known dirs then `PATH`; tests point `searchPaths` at fake scripts |
| `DependencyChanges.swift` | the inventory at two git refs (`git ls-tree` + `git show`, the scanner's skips and parsers via `LockfileScanner.parse(paths:scope:read:)`, never the working tree) diffed per `(ecosystem, name)`: added / upgraded / downgraded / changed / removed; `workingTree(checkout:base:)` diffs a commit against the disk (a branch delta), leaving out lockfiles git ignores (`git check-ignore`): the base side only sees tracked files, so an ignored one (the video kit's local `pnpm-lock.yaml`) would read as all of its packages brought in |
| `MainBranch.swift` | the project's main branch: `resolve` (pinned → `origin/HEAD` → main/master; upstream → origin → only remote; one-branch fetch), `mergeBase`, `currentBranch`, `inventory(repo:commit:scope:)` (the scan + mitigations file at a commit), `gitRunner()` |
| `LockfileScanner.swift` | walk a checkout (depth ≤ 5, skips incl. test fixtures (`Fixtures`, `testdata`, `__fixtures__`, …), nested `.git` = another checkout), parse each file with its manifest, per-file problems |
| `InventoryWatcher.swift` | One `CheckoutWatcher` subscription per checkout root (Core, `CheckoutWatch/CLAUDE.md`: nothing git ignores is watched, and the files right inside a spine folder only when their name is tracked), filtered to tracked names outside skipped dirs, debounced 2 s per checkout, delivered on a private queue (never main). Roots are matched by `realpath` (FSEvents reports `/private/var/…`) |
| `ProjectInventory.swift` | scan (or take a commit's lockfile scan) + read the images it names that are present locally |
| `MitigationsFile.swift` | `Mitigation` + `.orchestrator/security-mitigations.json` in a checkout (read / upsert / match a finding): the in-repo record that a vuln × package × installed version is mitigated in code. `LiveInventoryProvider` reads it into `InventoryScan.mitigations`; the watcher treats the file as tracked (`checkoutRoot(forChangedPath:)` special-cases it: it sits in a hidden directory the skips cover); `SecurityEngine.applyMitigations` flips findings to / from `mitigated` on every scan |
| `ThisMacInventory.swift` | Nix + Homebrew + every local Docker image |

## Conventions the matcher relies on

- **Names are OSV's.** npm as written (scoped), PyPI PEP 503 normalized (`typing-extensions`), Go module paths with versions keeping their `v` (`v1.9.1`, `stdlib` for the toolchain), SwiftURL = repository URL without `.git` or trailing slash (host lowercased), RubyGems versions without the platform suffix, Packagist without `dev-*` branches.
- **Debian/Ubuntu items are SOURCE packages** (`Source:` name and version when stated; `bsdutils` → `util-linux 2.41.5-0+deb13u1`), Alpine items are the **origin** aport (`acl-libs` → `acl`). The binary package stays at the end of `depPath`.
- **Distro ecosystems**: `Debian:<major>`, `Ubuntu:<VERSION_ID>[:LTS]`, `Alpine:v<major.minor>`, `Red Hat:enterprise_linux:<major>` (UBI says `rhel`), `AlmaLinux:<major>`, `Rocky Linux:<major>`, `Amazon Linux:2023|2`. Anything else (`fedora`, `ol`, `centos`, SUSE, …) has no advisory source: one `InventoryProblem` "not scanned" and no items.
- **RPM items are BINARY packages** (`openssl-libs`: Red Hat's and Amazon's advisories name binaries) at `epoch:version-release`, the epoch only when non-zero (`1:3.5.8-1.amzn2023.0.1`); `gpg-pubkey` rows are skipped, multilib duplicates fold.
- **Image items**: `docker-image` ecosystem, name = repository, version = tag (`latest` default), `depPath` = `FROM node:24-alpine[@digest]` or `services.db.image`. OS packages read from an image carry `Dockerfile › FROM postgres:18[ › binary]` (project) or `postgres:18[ › binary]` (This Mac). Compose services with `build:` yield no image (their Dockerfile is scanned on its own).
- **Nix**: vulnix rules, version = first `-` segment starting with a digit (plus following version-like segments: `2.4.7-21`), outputs (`-dev`, `-man`, `-doc`, `-bin`, `-lib`) fold into one `pname@version`, `.drv` and unversioned paths skipped.
- **Dedup** is per `(name, version)` within one source; `depPath` is the shortest chain from a direct dependency where the lockfile records a graph (pnpm importers + snapshots, npm nested `node_modules`, bun nested keys, pip-compile `# via`).
- `direct` = named by an importer / root entry / manifest; Package.resolved has no data manifest, so everything there is `direct: false`.

## Reading an image never runs it

`docker create <ref>` → `docker cp -L <id>:/etc/os-release -` (`-L`: it's a symlink to `/usr/lib/os-release`) → the dpkg, apk or rpm database the distro uses (rpm: `rpmdb.sqlite` + `-wal` under `/var/lib/rpm` or `/usr/lib/sysimage/rpm`, else BDB `/var/lib/rpm/Packages`) → `docker rm -f <id>` (detached, after the reads). The `-` stream is a tar; `TarReader` pulls the one regular file (skipping bsdtar's `._` AppleDouble entries). The daemon is probed first (`docker version`, 5 s).

## Tests (`Tests/OrchestratorSecurityTests/Inventory*Tests.swift`)

Fixtures in `Fixtures/inventory/<format>/`: real lockfiles (this repo's `Package.resolved`, force-added past `.gitignore`; projects under `~/git`; ripgrep, poetry, mastodon, composer, caddy, elysia, yarn berry from GitHub, trimmed where huge), OS databases extracted from `postgres:18` / `openssh-server` / `opensearch` (dpkg, apk, and rows of the real rpmdb.sqlite of `minio` (UBI 9) and `opensearch` (Amazon Linux 2023), the whole BDB `Packages` of `ubi8/ubi-micro`, gzipped), the real `nix-store -qR ~/.nix-profile`, and hand-made files for workspace paths, npm v2, Package.resolved v1, go replace/toolchain, pip-compile `# via`, brew JSON, Dockerfile/compose shapes. Subprocess paths run against fake `docker` / `nix-store` / `brew` scripts (`FakeDocker` emits real tar streams); `CVE_LIVE=1` runs the real daemon and nix-store (`testLive*`).
