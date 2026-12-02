# Stable dev code-signing identity for `make app`

`make app` signs the `.app` bundle with a **stable self-signed code-signing identity** (`Orchestrator Dev`) instead of the ad-hoc `codesign --sign -`. The identity is created once per machine by an idempotent `make codesign-setup` target (`scripts/codesign-setup.sh`) that generates a key + code-signing certificate, imports it into the login keychain, and trusts it for code signing **in the user domain** — skipping creation if `security find-identity -v -p codesigning` already lists `Orchestrator Dev`. User-domain (login-keychain) trust is deliberate: it is sufficient for `codesign` to accept the cert as an anchor for locally-built apps and needs no `sudo` and no System-keychain change, so `make codesign-setup` runs fully non-interactively.

The problem this solves: the macOS keychain ACL ties "Always Allow" to a specific code identity. Ad-hoc signing produces a *fresh* ephemeral identity (new cdhash) on every rebuild, so each `make relaunch` makes the app look like a brand-new untrusted principal and re-prompts for the login keychain password before it can read `Secrets` items (e.g. `com.orchestrator.elevenlabs.api-key`). A stable identity makes the rebuilt app the *same* principal, so "Always Allow" sticks across rebuilds.

Scope: **only the main `app` target.** `designlab-app` never reads `Secrets`, so it has no prompt to fix. `test-app` is deliberately a separate TCC principal with its own `OrchestratorTest` Application Support tree (see CLAUDE.md "Test bundle"); signing it with the shared identity would merge its keychain ACL into the live app's and muddy the "zero cross-talk" guarantee. Both stay ad-hoc.

## Considered alternatives

- **Keep ad-hoc signing, live with the prompt.** Rejected. The prompt fires on every `make relaunch` — the core dev loop — and the doc comment in `Secrets.swift` already flagged it as a known papercut.
- **Move the ElevenLabs key out of the keychain into a gitignored plaintext file.** Rejected. Eliminates the prompt but is a real security downgrade (secret at rest in plaintext) and requires changing `Secrets.swift`. The keychain is the right store; the unstable *identity* was the bug.
- **Tweak `kSecAttrAccessible` / the keychain item's accessibility class.** Rejected — does not apply. Accessibility governs *when* an item is readable (unlock state), not *which code identity* may read it. The re-prompt is an ACL/identity issue, untouched by accessibility.
- **Use a paid Apple Developer ID certificate.** Also stable, but that is the *distribution* signing path; requiring a paid Apple Developer account for the local dev loop is overkill. A self-signed cert is free and sufficient because the dev machine trusts its own login keychain.
- **Create the cert once via the Keychain Access GUI, just wire the Makefile to the name.** Rejected in favour of the scripted `make codesign-setup`. The GUI path is a 6-step click-through that is undocumented, unrepeatable, and lost on a fresh machine. A scripted, idempotent target is self-documenting and survives re-provisioning.

## Addendum (2026-08-24): self-signed is not enough — partition lists need a team ID

The self-signed identity fixed the ACL *application entry* (the item's ACL held a stable `identifier + certificate leaf` requirement that every rebuild satisfied) but **not** the keychain **partition list** — the second check securityd has layered on top of item ACLs since macOS Sierra. Partition lists identify apps by `teamid:<TEAMID>`; an identity with `TeamIdentifier=not set` (any self-signed cert) degrades to per-build `cdhash:` entries. Observed in the field: the `com.orchestrator.bridge` item had accumulated ~58 `cdhash:` partition entries and 44 ACL app entries — one per "Always Allow" — and every `make install` re-prompted for the login-keychain password (≈10 dialogs per install, one per `BridgeClient` reconnect attempt racing the grant).

Resolution: `DEV_IDENTITY` is now the **Apple Development** certificate ("Apple Development: <name> (<id>)", the developer's own) — free-tier, but carrying team ID `<TEAMID>`, so the app's partition is the stable `teamid:<TEAMID>` across every rebuild *and* across yearly cert renewal. "Orchestrator Dev" remains as `FALLBACK_IDENTITY` for a machine with no Apple account (accepting the per-rebuild prompt). One-time migration on the affected machine: re-bless the existing items' partition lists —

```
security set-generic-password-partition-list -S "teamid:<TEAMID>,apple-tool:,apple:" -s com.orchestrator.bridge -a device-token
security set-generic-password-partition-list -S "teamid:<TEAMID>,apple-tool:,apple:" -s com.valentineos.vault
```

— then one final "Always Allow" per item on first launch (new DR entering the app ACL), and expect one-time TCC re-prompts (mic, Reminders) since those grants were bound to the old DR. This supersedes the "paid Apple Developer ID is overkill" rejection above only in part: the *paid* Developer ID program is still not required — the free Apple Development cert suffices.

## Why this is hard to reverse

Once the dev workflow depends on `Orchestrator Dev`, `make app` fails for anyone who has not run `make codesign-setup` — so the setup step becomes load-bearing onboarding state, and the Makefile must degrade gracefully (detect the missing identity, hint at `make codesign-setup`, or fall back to `--sign -`). Reverting to pure ad-hoc signing also silently invalidates every "Always Allow" grant users made under the stable identity, re-introducing the prompt. The decision is mild lock-in on a machine-local artifact (the cert), not on wire format or schema — hence an ADR to record the *why*, not a heavyweight migration.

## Addendum (2026-10-14): never install ad-hoc

`scripts/signing-identity.sh` parsed certificate end dates with BSD `date -j -f "%b …"`. With nix's GNU `date` first on PATH (no `-j`), or a Romanian time locale (month names differ), nothing parsed, both identity hashes came back empty and `make install` silently signed ad-hoc: each install was a new `cdhash:` principal, so the keychain asked for the login password and TCC grants were lost every time. The script now runs with the system PATH and `LC_ALL=C`, and `make install` stops instead of installing an ad-hoc build unless `ALLOW_ADHOC=1` is passed.
