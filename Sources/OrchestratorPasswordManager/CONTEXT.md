# Password manager

A KeePass-compatible password manager built into the Orchestrator Mac app, with a browser extension (`extension/`) and an iOS companion (`OrchestratoriOS/`) that syncs straight with the Mac over the **Phone link** (no server; `Sources/OrchestratorCore/PhoneLink/CLAUDE.md`, ADR 0012). The vault is encrypted on each device; the **Hub store** never sees plaintext.

## Language

**Vault**:
The encrypted on-disk artifact representing one user's password collection. Concretely a pair of files — `header.json` (512-byte unencrypted header with KDF parameters, verification token, and sync metadata) + `vault.sqlite` (AES-encrypted SQLite body). One user has one Vault per device; the same Vault content is replicated between the Mac and the phone through the **Hub store**.
_Avoid_: database (overloaded with the inner SQLite), keystore, store.

**Unlocked vault**:
The decrypted in-memory state derived from a **Vault** while the user is authenticated — the live working copy the UI mutates. Implemented by `VaultDatabase`, owned by `PasswordManagerViewModel`. Exists only between **unlock** and **lock**; locking discards it and zeroes the master key. Auto-lock timers, biometric re-auth, clipboard clears, and sync all hang off this state.
_Avoid_: vault session (collides with **Session** in Orchestrator core), open vault, decrypted vault.

**Entry**:
One credential record inside a **Vault** — typically title, username, password, URL, notes, plus zero-to-many **Custom fields** and zero-to-many **Attachments**. Modeled by `PasswordEntry` in code (the `Password` prefix is implementation noise — drop it in prose and docs).
_Avoid_: record, item, credential, password entry.

**Group**:
A folder in the **Vault**'s tree. Owns zero-to-many **Entries** and zero-to-many child Groups. One Group is the root. Modeled by `PasswordGroup`.
_Avoid_: folder, category, collection.

**Attachment**:
A binary file attached to an **Entry** (SSH key, recovery PDF, etc.). Call it Attachment in prose — users attach files, they do not "add binaries." Modeled by `PasswordAttachment`. Any number per entry, in `password_attachments` (`VaultDatabase+Attachments.swift`): bytes sealed with AES-256-GCM under an HKDF key derived from the **Vault key** (not the field cipher), file name an encrypted field, size and MIME type plaintext; 100 MB per file (the phone holds a whole file in memory). Only names are decrypted at **Unlock**; a file's bytes are opened only for a download. Synced over the **Phone link** as their own objects, not inside the **Encrypted entry** (`PasswordManagerViewModel+Attachments.swift`): `rev` / `pending_push` as on entries, the sealed bytes and encrypted name uploaded verbatim in 2 MiB chunks (`attachment_put`, the last chunk mints the rev), downloaded the same way (`attachment_get`), `attachment_list since_rev` against `metadata.attachments_last_seen_rev`, deletes as tombstones (`attachment_delete`; a delete is final: an upload of a deleted id is refused `deleted`). Mac: the entry detail's Attachments card (Add Files… or drop, Download via save panel, Delete). iPhone: the entry screen's Attachments section (Add Files, tap to save to Files, swipe to delete).
_Avoid_: binary, file, blob.

**Age key** / **Age recipient**:
An **Age key** is one of the operator's age key pairs, post-quantum (ML-KEM-768 + X25519, age 1.3: `age1pq1…` / `AGE-SECRET-KEY-PQ-1…`, the default for new keys) or classic (X25519: `age1…` / `AGE-SECRET-KEY-1…`): a name, its public key (plaintext, an **Index field**) and its secret key (a **Secret field**, decrypted only to open a file, reveal, copy or export). Both kinds live in the same fields, told apart by prefix; one file can't be encrypted to both kinds. An **Age recipient** is someone else's public key saved under a name. Both are vault items of their own kind (`PasswordEntry.Kind` `.ageIdentity` / `.ageRecipient`, column `entries.kind`, wire `kind`), so they sync with **Paired devices** like **Entries**, but they are never in the Passwords list, search, the **Vault overview** or extension fill (`allEntries` holds logins only; `ageIdentities` / `ageRecipients` the rest). Used by Passwords ▸ Tools ▸ Age Encryption (`Age/CLAUDE.md`).
_Avoid_: age identity in UI copy (the UI says key), contact.

**Secret field** / **Index field**:
An **Entry**'s fields come in two kinds. **Index fields** (title, username, URL; custom field names) are plaintext in memory after **Unlock**: the list, search, the domain badge and the extension's site matching need them. **Secret fields** (password, TOTP secret, notes, every **Custom field** value) are sealed (`VaultDatabase.encryptField`, the vault's field cipher: AES-256-GCM in a generation-2 vault, AES-256-CBC in a generation-1 one, see **Key generation**) at rest AND in memory: `PasswordEntry.passwordSealed` / `totpSecretSealed` / `notesSealed`, `CustomField.sealedValue`. Plaintext comes only from `PasswordManagerViewModel.reveal…` (`PasswordManagerViewModel+Secrets.swift`) at the moment it's used, and is never stored back on the model: the eye or a copy (password, hidden custom fields), Show (notes), a plain custom field's row while on screen, one TOTP code per tick, the edit sheet for the one entry being edited, an extension fill, an env-set link for the entries it links. Sync carries the ciphertext verbatim (same cipher, same key); only the per-entry custom-fields JSON is opened transiently to build or split it. The dashboard's weak / reused flags come from `computePasswordHealth`: each password decrypted once, measured and fingerprinted (HMAC under an HKDF key from the **Vault key**), cached per ciphertext, never kept. Notes were plaintext at rest before they became a secret field: `sealPlaintextNotesIfNeeded` seals them in place on the first unlock (backup, one transaction, `metadata.notes_sealed`). Limits: the **Vault key** is in memory while unlocked, so this narrows how much plaintext sits in memory and for how long; it is not a boundary against something that can read the app's memory, and Swift strings can't be reliably zeroed.
_Avoid_: decrypted entry, cleartext cache.

**Custom field**:
An additional key/value row on an **Entry** beyond the canonical title/username/password/URL/notes. Modeled by `CustomField`. Its value is AES-encrypted at rest and inside the entry's encrypted wire JSON; its key is not. A **Hidden field** (`isProtected`, column `custom_fields.is_protected`, schema v4, wire `"protected": true`) is a custom field that is a secret (a second password, a PIN, recovery codes): masked in every view with its own show / copy (clearing clipboard) and, in the Mac editor, generate. Plain fields show as text.
_Avoid_: string field, extra field, attribute.

**Phone link**:
The direct, serverless connection between the Mac app and the iOS app on the local network: TLS with a pre-shared key per **Paired device**, advertised with Bonjour, and inside it a per-connection hybrid post-quantum key exchange (`meta/kex`: X-Wing, authenticated by the **Pairing secret**) whose keys seal every later message, so a leaked pairing secret doesn't open recorded sessions (forward secrecy). An app from before the key exchange still connects on TLS-PSK alone, shown as "without forward secrecy" on the other side. The Mac listens (`PhoneLinkHub`), the phone connects (`LinkClient`). Works only while both are on the same Wi-Fi. **Not in the browser-autofill path** — see `Native messaging host`.
_Avoid_: bridge, bridge server (retired), sync server, relay.

**Hub store**:
The Mac-held copy of the vault the phone syncs against (`VaultHubStore`, `phone-link.sqlite`): **Encrypted entries** + the KDF salt + the published wrapped key (`VaultKeyringInfo`, generation 2) + one **Rev** counter. The Mac's own vault syncs into it in-process through the same `VaultSyncChannel` the phone uses over the network, so a phone edit lands while the Mac's vault is locked. Never sees plaintext or the master key.
_Avoid_: server, bridge database.

**Paired device**:
A phone paired with this Mac (`PairedDevice`): an id, a name, and a 32-byte **Pairing secret**. Confirmed by its first hello. "Forget" drops its secret; it can no longer connect.
_Avoid_: device token, bearer token (retired with the bridge), install.

**Pairing secret**:
The random 32 bytes the Mac's pairing QR (`LinkPairingCode`) hands the phone. The TLS pre-shared key, the hello proof and the key exchange's authentication key all derive from it; the session keys do not come from it alone (they need the key exchange's ephemeral secret). Held in the Keychain on both sides; never typed, never sent after pairing.
_Avoid_: pairing code (the QR as a whole), password.

**Browser extension**:
The Chrome/Firefox extension under `extension/`. Talks **only** to the local Mac app via the **Native messaging host**; never to the **Phone link**. Its password events are `password_search`, `password_fill`, `password_save`. Passwords are suggested only for the page's exact site: the URL's host without a leading `www.` and without the port (`siteHost` in `extension/src/content/passwords.js`), so `www.foo.com` and `foo.com` share entries while `staging.foo.com` and `prod.foo.com` don't; the app is asked by root domain (`password_search` substring-matches entry URLs) and the extension narrows the answer. The Save prompt's "already saved" check uses the same rule. With no entry for the site the picker lists the whole vault under "All Passwords" (the same extension also sends Knowledge-base capture events, which are out of this context).
_Avoid_: extension (unqualified — many things in this project are "extensions" e.g. prompt-extension.md), web extension, plugin.

**Native messaging host**:
The transient `orc` subprocess Chrome/Firefox launches per browser session via the OS-registered host id `com.orchestrator.assistant`. A **thin transport**: every **Extension event** is forwarded as a `Request` on the running Mac app's **Control socket** and the response is mirrored back. Holds no state, performs no crypto, gates no Touch ID — that all lives in the Mac app.
_Avoid_: native host (ambiguous; "host" alone means a different thing in `TerminalHostView`), bridge, helper.

**Extension event**:
One of the three password messages a **Browser extension** sends to the **Native messaging host**: `password_search`, `password_fill`, `password_save`. The host translates each into the matching **Control socket** command of the same name handled by `PasswordControlHandlers`. Touch ID gates fill and save on the Mac side.
_Avoid_: extension request, browser command.

**Rev**:
A monotonic counter in the **Hub store**. Every mutation (entry upsert, entry delete, salt update) bumps it and stamps the new value on the affected row. A Lamport-style logical clock for the whole vault, **not** a per-row revision number — a row's `rev` is just "which tick minted this state." Reconciliation is server-wins by rev; devices pull `rev > <last seen>`. `set_salt` with `base_rev` lifts it, so a hub seeded from a vault that synced through the old bridge numbers every row above the revs devices already hold.
_Avoid_: version, sequence number, etag.

**Vault event**:
A `vault/event` the hub sends to every other device after a mutation: `{kind, id?, rev}`, kinds `entry_updated`, `entry_deleted`, `salt_updated`. The receiver re-pulls from its `lastSeenRev`. On the Mac the phone's events arrive in-process (`HubVaultChannel.vaultEvents`).
_Avoid_: notification, push, change event.

**Encrypted entry**:
The wire-and-storage shape of an **Entry** as it crosses the link and sits in the **Hub store** (`EncryptedVaultEntry`). All plaintext-bearing fields are `*_encrypted` (`VaultEntryCodec`); favorite, tags, last used and shared ride in plaintext as non-credential metadata.
_Avoid_: wire entry, remote entry.

**Pull**:
A device reading the hub's changes since its `lastSeenRev` (`PasswordManagerViewModel.pullFromLink`), gated by `server.rev` vs. the local row's `rev` and by `pending_push` — see **Pull is server-merge**. On the Mac, an empty hub (no salt) next to an open vault triggers **Seeding** instead.
_Avoid_: fetch, sync down.

**Push**:
A device mutating the hub: `upsert`, `delete`, `set_salt`. The hub bumps **Rev**, stamps the row, and sends the **Vault event** to the other devices. A delete of an id the hub never saw records a **Tombstone** instead of failing.
_Avoid_: write, sync up.

**Seeding**:
The Mac filling an empty **Hub store** from its vault (`seedLink`): salt with `base_rev`, then every entry including tombstones; each local row gets the hub's rev. Runs once (first unlock after the hub store is created).

**Server-wins by rev**:
The single conflict policy. The hub applies pushes in arrival order; whichever device's push lands second is the final state for that row. **Clients do not replay local edits against a moved base.** Concurrent edits to the same row from two devices can lose intent, in exchange for a much simpler reconcile path.
_Avoid_: last-writer-wins (ambiguous — rev is the tiebreaker, not wall-clock), conflict resolution.

**Tombstone**:
A soft-deleted entry (`deleted_at` set) kept in the hub so the other device learns about the deletion on its next **Pull** or `entry_deleted` event. Not garbage-collected.
_Avoid_: deleted entry (the row still exists).

**Pull is server-merge** (rev-gated):
`pullFromLink` doesn't clobber local rows. Each hub entry from `vaultList` is gated:
- If the local row has `pending_push = 1`, the hub entry is skipped entirely — no decrypt, no write, no rev stamp. This protects an in-flight local edit (or local soft-delete) and is the **only** override of a hub **Tombstone**.
- Otherwise the hub entry is applied only when `server.rev > local.rev`.
- On a clean loop, `VaultHeader.lastSeenRev` is stamped to the response's `rev`. A throw mid-loop leaves it unchanged so the next attempt retries from the prior rev.

Storage substrate:
- `entries.rev INTEGER NOT NULL DEFAULT 0` — hub-assigned **Rev** of the row's last synced state.
- `entries.pending_push INTEGER NOT NULL DEFAULT 0` — set on every local mutation, cleared by `VaultDatabase.markPushed(id:rev:)` after a successful upsert / delete.
- `VaultHeader.lastSeenRev: Int64?` on `header.json` — vault-level high-water rev.

### Crypto

**Master password**:
The plaintext string the user types to unlock a **Vault**. Never persisted in **header.json**, never sent to the other device. Optionally persisted in the OS **Keychain** when the user enables biometric unlock — at which point biometric authentication gates retrieval but the stored material is still the master password, not the derived **Vault key**.
_Avoid_: passphrase, secret, master key (the Vault key is the master *key*).

**KDF parameters**:
The Argon2id configuration stored unencrypted in **header.json**: `algorithm: "argon2id"`, 32-byte random `salt`, iterations / memory / parallelism, 32-byte output. Modeled by `VaultCrypto.KDFParameters`. Generation 2: `4 / 262144 KiB (256 MiB) / 4`, deriving the **Key encryption key** (`VaultKeyring`), published on the hub with the wrapped key so every device uses the same ones. Generation 1: `3 / 65536 KiB (64 MiB) / 4`, deriving the **Vault key** itself; every device assumed these defaults (the hub carried only the salt).
_Avoid_: KDF config, key params, Argon parameters.

**Key generation** (`VaultKeys.Generation`):
Which scheme a vault is sealed under. **Generation 2** (header v4, `header.keyring`): the **Vault key** is 32 random bytes, wrapped by the **Key encryption key**; fields are AES-256-GCM under `HKDF(vault key, "orchestrator-vault-field-v2")`, stored as `g1:` + base64(nonce ‖ ciphertext ‖ tag); attachment bytes carry format byte `0x02`. **Generation 1** (header v3 and older): the vault key is the Argon2 output; fields are AES-256-CBC, base64(IV ‖ ciphertext), with no authentication; attachments `0x01`. A sealed value's format names its generation (`g1:` / `0x02` are only written under generation 2), so a generation-2 vault opens a generation-1 value with its **Legacy key** and writes only generation 2. A build that knows only generation 1 fails to base64-decode a `g1:` value and skips the entry instead of misreading it.
_Avoid_: version (the header and schema have their own), cipher version.

**Key encryption key** (KEK):
`Argon2id(master password, salt, generation-2 KDF parameters)`. Unwraps the **Vault key** (AES-256-GCM; the key id, salt and Argon2 parameters are the associated data, so editing any of them reads as a wrong password) and keys the **Header HMAC** (`HKDF(KEK, "orchestrator-vault-header-hmac-v2")`). Never stored; zeroed after unlock. Raising the Argon2 cost later only re-wraps the vault key.

**Vault key**:
The 32-byte key the vault's values are sealed with (generation 2: random, wrapped in the header and on the hub; generation 1: the Argon2 output). Lives **only in RAM** as `VaultDatabase.encryptionKey: VaultKeys?` for the lifetime of the **Unlocked vault**. Zeroed (`VaultKeys.zero()`) on lock. Never persisted unwrapped.
_Avoid_: encryption key (overloaded), master key (collides with master *password*), session key.

**Legacy key**:
A generation-2 vault's generation-1 key (`VaultKeys.legacy`), derived at unlock from the parameters in `header.legacy` for 30 days after a **Key change** (`legacy.until`), so values from a device that hasn't switched yet still open; they are re-sealed on the way in (`VaultKeys.resealed`). Also derived on demand to switch back.

**Key change** (`VaultDatabase+Rekey`, `PasswordManagerViewModel+VaultKey`):
Moving a vault from one key to another: every sealed value opened and sealed again in one transaction, after backups of `header.json` + `vault.sqlite` (and of the hub store when its published key changes). The new header goes to `header.json.next` first and replaces `header.json` after the commit; `metadata.key_id` (committed with the rows) settles a crash in between at the next open, and the losing header is kept aside, never deleted. The **Mac leads**: on its first unlock with a generation-2 build it pulls, upgrades, publishes the wrapped key (`set_salt` with `keyring`) and re-sends every entry, and every attachment under a new id (the hub never replaces an attachment's bytes). A **phone follows**: a hub key id other than its own stops its sync and locks it ("Your Mac changed this vault's encryption key"); its next unlock adopts the hub's key, re-seals in place and re-pulls everything. Passwords ▸ ⊕ ▸ Vault Encryption… shows the state and switches back (or upgrades again); after a switch back the Mac stays on generation 1 (`metadata.key_upgrade = off`) and the phone follows the same way. Switch back before installing a build older than generation 2: such a build reads a v4 header as tampered.

**Verification token**:
Generation 1 only (generation 2's wrapped key is its own check: its GCM tag fails on a wrong password). A known plaintext string (`"VALENTINEOS_VAULT_VERIFICATION_v1"`) encrypted with the **Vault key** at vault-creation time and stored base64 in **header.json**'s `verificationToken` field. On unlock, the candidate **Vault key** decrypts the token and the result is compared to the known plaintext — that's how we know the **Master password** is correct without reading **vault.sqlite**. Without this, a wrong password would produce garbage row decrypts indistinguishable from corruption.
_Avoid_: password check, integrity token (the Verification token catches *wrong password*; non-KDF header integrity is the **Header HMAC**'s job — see below).

**Header HMAC**:
HMAC-SHA256 over the canonical content of **header.json** — `sortedKeys` JSON of `version` + `kdf` + `verificationToken` + `lastSeenRev`, with the `headerHMAC` field itself excluded so the signature is self-contained. Stored base64 in the header's `headerHMAC` field. Keyed, in generation 2, by `HKDF(Key encryption key)`, so testing a password guess against the header costs the full Argon2 run. In generation 1 by a 32-byte Argon2id derivation of the **Master password** with a domain-separation prefix (`"orchestrator-vault-header-hmac-v1"` UTF-8-prepended to the password bytes) and lower-cost parameters (`iterations=1`, `memory=16384`, `parallelism=4`), sharing the **KDF parameters**' salt: that cheaper derivation was the cheapest way to test a guess against a generation-1 vault, one reason for generation 2. Verified on every unlock when `header.version >= 3 || header.headerHMAC != nil`; mismatch throws `VaultError.headerTamperedError` (distinct from `wrongPassword`) and `UnlockFlow` surfaces a fixed-text alert with no retry affordance. The derived HMAC key is cached as RAM-only `VaultDatabase.headerHMACKey: Data?` and zeroed on **Lock** with the same `secureZero` discipline as the **Vault key**.

Legacy v2 vaults (`version == 2`, no `headerHMAC`) auto-migrate to v3 on first unlock: the **Verification token** check fires, the HMAC key is derived, the chokepoint stamps a fresh v3 header, and the unlock proceeds. The migration is **fail-open** — a disk-write failure leaves the v2 header in place, surfaces a `headerMigrationWarning` on `PasswordManagerViewModel`, and the unlock still completes so a transient I/O failure can't lock the user out. The next unlock retries the migration.

Bear in mind a subtlety: editing a **KDF parameter** (e.g. `iterations`) outside Orchestrator changes the **Vault key** derivation, so the **Verification token** decrypt fails first — the user sees `wrongPassword`, not `headerTamperedError`. Both rejections satisfy the security property (a tampered header is rejected), but the distinct tamper UX only fires for edits to non-KDF signed fields (`verificationToken`, `lastSeenRev`, `headerHMAC` itself) and for missing / wrong-length tags.
_Avoid_: header signature (use HMAC — that's the wire-level primitive), tamper tag.

**Unlock**:
The flow that turns a **Vault** into an **Unlocked vault**. Generation 2: take **Master password** → derive the **Key encryption key** via `Argon2id(password, header.kdf)` → unwrap `header.keyring` (fails on a wrong password) → check the **Header HMAC** → retain the keys. Generation 1: derive **Vault key** via `Argon2id(password, header.kdf)` → decrypt **Verification token** → compare to known plaintext → if matched, retain the key in `VaultDatabase.encryptionKey` and mark `isUnlocked = true`. Then, in the background, a **Key change** if one is due. The Touch-ID-via-Keychain variant first retrieves the stored **Master password** from the **Keychain** behind an `LAContext` biometric prompt, then runs the same derivation.
_Avoid_: open, login, authenticate.

**Lock**:
The flow that discards an **Unlocked vault**: zero `VaultDatabase.encryptionKey`, drop in-memory decrypted state, set `isUnlocked = false`. The **Vault** on disk is unchanged. Triggered by explicit user action, auto-lock timer, app backgrounding (iOS), or quit.
_Avoid_: close, logout, sign-out.

**Keychain-held master password**:
When the user enables biometric unlock, `KeychainManager` stores the **Master password** in the macOS / iOS **Keychain**. Stored **without** `kSecAttrAccessControl` biometric flags — biometric authentication is gated separately via `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` and only on success is the Keychain item read. See `KeychainManager.swift` for the explicit comment on this choice. **It is the master password that is held in Keychain, not the derived Vault key.** This means losing Keychain access ≠ data loss — the user can still unlock by typing the master password.
_Avoid_: biometric-protected password (misleading — Keychain protection is standard; biometrics gate retrieval, not storage).

**Biometric unlock**:
The two-step flow: (1) `LAContext` prompts Touch ID / Face ID and authenticates the human, (2) on success, retrieve the **Keychain-held master password** and run **Unlock**. One Touch ID prompt produces both effects. The biometric does **not** authorize anything on its own — it gates access to the Keychain item, which gates **Vault key** derivation.

**Per-fill consent prompt** (deliberately *not* a separate Touch ID prompt today):
When the **Unlocked vault** is already unlocked and an **Extension event** asks for a `password_fill`, the fill proceeds **without** an additional Touch ID prompt — see `PasswordControlHandlers.swift:96`: *"If `isUnlocked == true` the user has already authenticated this... when the user unlocks via password rather than biometrics."* Touch ID gates **Unlock**, not individual fills. If a future change adds per-fill biometric prompts, that's a deliberate addition to the threat model — flag it.
_Avoid_: confirmation prompt (no prompt exists today), per-fill auth.

**Auto-unlock-on-fill**:
The corollary: when the **Unlocked vault** is **locked** and biometrics are enabled, an **Extension event** triggers **Biometric unlock** to satisfy the request — one Touch ID prompt both unlocks the vault and authorizes the fill. If biometrics are *disabled*, the event returns `vault_locked: ...` verbatim to the **Native messaging host**, which surfaces it to the browser as a user-facing error.

### Import / migration

**CSV import**:
The working — and going forward, **only** — import path. Reads a KeePassXC CSV export (header `"Group","Title","Username","Password","URL","Notes","TOTP","Icon","Last Modified","Created"`) and writes each row into the **Unlocked vault** as an **Entry**. Mac-only file picker (`NSOpenPanel`). Implemented by `CSVImporter`.
_Avoid_: import (unqualified), bulk import.

**KDBX**:
A KeePass v4.x `.kdbx` file — an external file format that is **not** Orchestrator's storage and **not** a supported import path. Never has been end-to-end, never will be. An earlier decryption subtree under `Sources/OrchestratorPasswordManager/KDBX/` (plus `KDBXModels.swift`) parsed KDBX 4.x into an in-memory tree but had no mapper to **Entry** and no save path; it was removed. **CSV import** is the only supported migration path — anyone moving from KeePass exports their database to CSV first (KeePassXC: *Database → Export → CSV*) and imports that.
_Avoid_: KeePass support, KDBX import (the feature doesn't exist), KDBX export (the feature doesn't exist and won't).

### Passwords tab UI

**Vault overview**:
The right-pane dashboard (`VaultDashboardView`) shown when no entry is selected **and** the **Vault scope** is `.all`. Stat tiles (Entries / With 2FA / Issues / Reused) plus the "Needs attention", "Recently used", and "Shared with projects" sections, all derived live from the vault. It is the *default* resting state of the right pane on the All Items scope — not a screen you navigate *to*.
_Avoid_: password dashboard, dashboard (colloquial only — fine in chat, not in code).

**Vault scope**:
The sidebar filter selecting which subset of entries the list shows, modeled as `VaultSidebarSelection` and held on `PasswordsSelectionState.passwordSidebarSelection`. Seven exclusive cases: `.all`, `.favorites`, `.recentlyUsed`, `.sharedWithProjects`, `.sharedWithProject(id)` (one row per project under it), `.tag(name)`, and `.age` (Tools ▸ Age Encryption: not a list, the full-width `AgeWorkspaceView`). The **Vault overview** renders as the no-selection right pane **only** under `.all`; the other scopes show a "Pick an entry" `EmptyState` instead — they have no dashboard.
_Avoid_: filter, sidebar selection (ambiguous with the project sidebar's `SidebarSelection`).

**Entry detail**:
The right-pane view of one selected credential (`PasswordsLiveEntryDetail`), shown iff `PasswordsSelectionState.selectedEntryID` is non-nil. Replaces the **Vault overview** / "Pick an entry" placeholder in the right pane while a selection is held. `selectedEntryID` is the single switch — there is no separate "mode" field.

**Entry detail dismiss**:
The action of leaving the **Entry detail** by setting `selectedEntryID = nil`, returning the right pane to the **Vault overview** (on `.all`) or the "Pick an entry" placeholder (other **Vault scopes**). Two affordances, identical effect: a leading **back button** (`chevron.left`) in the `PasswordsLiveEntryDetail` header (primary, discoverable), and the **Escape key** via `.onExitCommand`, guarded to fire only while an entry is selected (secondary, muscle-memory). Dismiss is scope-agnostic and does **not** clear the search term — it deselects the entry and nothing more.
_Avoid_: close, go back to dashboard (the dismiss is "deselect"; the dashboard only appears as a *consequence* on `.all`).

## Relationships

- A **Vault** owns a tree of **Groups**; exactly one Group is the root.
- A **Group** owns zero-to-many **Entries** and zero-to-many child **Groups**.
- An **Entry** owns zero-to-many **Attachments** and zero-to-many **Custom fields**.
- A **Vault** exists in two states: locked (on-disk only) or unlocked (on-disk + paired **Unlocked vault** in memory).
- A **Vault**'s ciphertext is synced between the Mac and its **Paired devices** through the Mac's **Hub store**, over the **Phone link** for the phone and in-process for the Mac itself.
- A **Browser extension** talks **only** to the **Native messaging host** on the local machine; the **Phone link** is not in the autofill path. If the Mac app is not running, autofill simply fails.
- A **Native messaging host** invocation is per-browser-session and short-lived; it forwards **Extension events** as **Control socket** `Request`s on the running Mac app.
- One Mac holds one **Hub store** (one **Vault**) and pairs with one-to-many **Paired devices**, each with its own **Pairing secret**.
- Every **Push** atomically bumps the **Rev** and stamps it on the affected row (one transaction), then the hub sends the matching **Vault event** to the other connected devices.
- A device can mutate a row faster than its outgoing **Push** completes; **Server-wins by rev** means the other device's push can land first and this one is applied on top with a higher rev. Concurrent edits to the same row are **not** merged at the field level today (see Flagged ambiguities).

## Flagged ambiguities

- **"Shared vaults"** — explicitly out of scope. Today one Mac's **Hub store** holds exactly one person's **Vault**. Sharing with other people has been mused but not designed; it would need its own grilling pass (identities beyond **Paired devices**, authorization per vault, a reachable place other than one person's Mac). Do not let "shared vaults" creep into present-day code or docs.

- **Per-field merge is row-granularity today.** Local rev tracking and added `pending_push` protection, so the Mac now does rev-gated row merges + in-flight-edit preservation (see **Pull is server-merge**). Future work could build on this groundwork to merge two simultaneous edits to different fields of the same **Entry**; today the whole row replaces when `server.rev > local.rev`.

- **`Master password` is stored in Keychain without biometric `kSecAttrAccessControl`.** `KeychainManager.swift` comments explain this is intentional: biometric-flagged Keychain items require Developer ID signing, so the app gates biometrics via `LAContext` *before* a plain Keychain read. Consequence: anything that can run as the user with Keychain access can read the master password without triggering Touch ID — biometric gating is enforced at the *app* layer, not the OS Keychain layer. This is a real trade-off (ship without paid signing vs. defense-in-depth). May warrant an ADR if it stays this way; for now flagged here.

### Shared with projects

Which Orchestrator projects may use an entry, picked from the entry's Share menu. A project's **env sets** can then link a variable to one of the entry's fields (password, username, URL, a custom field), and every terminal and agent of that project gets the value in its environment (`Sources/OrchestratorCore/EnvSets/CLAUDE.md`). Not entry data: it lives on the Mac in `<App Support>/vault-shares.json` (`VaultShares`, ids only) and never rides the phone sync. It replaced the `shared_with_orchestrator` flag, a 0/1 column nothing read; the column stays in the schema, always 0, and is off the wire.
