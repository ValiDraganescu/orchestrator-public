# Age encryption (Passwords ▸ Tools ▸ Age Encryption)

Built-in [age](https://age-encryption.org/v1) for files on disk: named key pairs and saved recipients live in the vault (and sync with the iPhone); any file can be encrypted to them or to a passphrase, and an age file can be opened **in the app from memory** (no plaintext on disk until Save Decrypted…).

## The format (`Age.swift`, `AgeKeys.swift`, `Bech32.swift`, `AgeIO.swift`, `AgeScrypt.swift`)

- Our own implementation of age v1 on CryptoKit (X25519, ChaCha20-Poly1305, HKDF-SHA256, HMAC-SHA256) + CryptoSwift's scrypt. Interoperates with `age` / `rage` both ways: binary and ASCII armor, X25519 and passphrase (scrypt) recipients, 64 KiB STREAM chunks.
- Not supported: SSH recipients, plugins, post-quantum (`age1pq1…`, age 1.3's `mlkem768x25519`). Their stanzas are skipped on decrypt like any unknown one (so a file also encrypted to one of our keys still opens).
- Streams `AgeInput` → `AgeOutput` (files via `FileHandle`), so size is unbounded; an armored file is read whole.
- Passphrase work factor: age's default 18 on encrypt (~0.7 s per scrypt in a release build, ~25 s in debug: tests lower `PasswordManagerViewModel.agePassphraseLogN`); decrypt refuses above 22.
- Keys use `age-keygen`'s text forms and file format (`AgeKeys.keyFile` / `parseKeyFile`), so Import / Export move keys to and from the CLI.

## In the vault (`PasswordManagerViewModel+Age.swift`)

- **Age key** = an entry of kind `.ageIdentity` (title = name, username = `age1…`, password = sealed secret). **Age recipient** = kind `.ageRecipient` (username = `age1…`). `entries.kind` is vault schema v6; the wire carries `kind` (nil = login), so the phone files them right. `allEntries` is logins only; sync merges against `vaultItems` (every kind). See CONTEXT.md "Age key / Age recipient".
- Encrypt / save decrypted write through a `.partial` temp file beside the destination, moved into place only on success (`writeAtomically`), so a wrong key or a tampered file leaves nothing behind.
- View: `ageOpen` decrypts into `ageOpenFile` (`AgeOpenedFile`, on the view model, so it stays open while you navigate) until Close or lock; viewer cap 512 MB (bigger files: Save Decrypted…). "Try all my keys" opens each key's secret only for its attempt and reports the one that worked.
- Shared into the iOS target (engine + VM extension), no iOS UI yet: the phone syncs keys and recipients and hides them from its list.

## Mac UI (`Sources/Orchestrator/Views/Passwords/Age/`)

`AgeWorkspaceView` (the `.age` **Vault scope**, full width): Files card (Encrypt a File…, Decrypt a File…, or drop: an age file decrypts, anything else encrypts), `AgeKeysCard` (Generate…, Import…, copy public key, eye / copy secret, Export Key File…, Rename, Delete), `AgeRecipientsCard` (Add… prefilled from a copied `age1…`, Rename, Remove). `AgeEncryptSheet` (your keys preselected, saved recipients, pasted keys, or a passphrase; armor toggle; warns when none of your keys is included), `AgeDecryptSheet` (key picker or passphrase; View or Save Decrypted…), `AgeFileViewer` (text, image, PDF from memory; Copy for text; ⇧⌘W closes). While a file is open the sidebar shows it under Age Encryption with a close button.

## Tests

`AgeTests` (keys, bech32, fixtures from age 1.3.1, chunk boundaries, armor, tampering, and `testInteropWithTheAgeCLI` against a real `age` when `AGE_BIN` or `age` on PATH is set: `AGE_BIN=$(nix-shell -p age --run 'which age') swift test --filter AgeTests`), `AgeVaultTests` (sealed at rest, kept out of logins, sync through the hub, encrypt / view / save, lock drops the open file, v5 → v6).
