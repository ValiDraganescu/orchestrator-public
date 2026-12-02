# Phone link (Mac ↔ iPhone, no server)

The iPhone app (`OrchestratoriOS/`) syncs the password vault and reminder alarms **straight with the Mac** over the local network. There is no server anywhere: the phone syncs only while it can reach the Mac (same Wi-Fi). It replaced the Go `bridge-server` (Coolify, APNs) and the reMarkable relay in Oct 2026 ([ADR 0012](../../../docs/adr/0012-phone-link-replaces-bridge-server.md)). The vault side's domain language is in `Sources/OrchestratorPasswordManager/CONTEXT.md`; the alarm contract in `Sources/OrchestratorCore/Reminders/CLAUDE.md`.

## Transport (`LinkTransport`, `LinkPeer`, `LinkFrame`)

- **TLS 1.2 with a pre-shared key per paired device** (`TLS_PSK_WITH_AES_128_GCM_SHA256`) over TCP, keepalive on. No certificates: the pairing QR hands the phone a random 32-byte secret; the TLS key (`LinkSecret.psk`) and the hello proof (`LinkSecret.helloProof`, HMAC binding the device id) both derive from it. The Mac's listener holds every paired device's PSK, so a stranger can't finish the handshake, and a paired device can't pose as another (the hello proof).
- **Framing**: 4-byte big-endian length + one JSON `LinkEnvelope` (`{stream, type, id, payload, reply_to}`), 16 MiB cap. WebSocket over TLS-PSK doesn't connect in Network.framework (tried), hence plain framing.
- **`LinkPeer`** is symmetric: either side sends requests (`request` / `call`, reply `type` = `<verb>.result` or `error` with a `LinkError`), events (`type: "event"`), and answers the other side's requests through `onRequest`.
- **Discovery**: the Mac advertises Bonjour `_orclink._tcp` with the **service name = the Mac's link id** (`PhoneLinkDevices.macID`, a UUID in UserDefaults), so the phone dials `.service(name: macID, …)` with no browsing; then the QR's `hosts` + `port` (the Mac's IPv4s at pairing time; the port is remembered in `OrchestratorPhoneLinkPort` and reused). Both apps declare `NSLocalNetworkUsageDescription` + `NSBonjourServices`.

## Mac: `PhoneLinkHub` (`.shared`, Mac-only)

- Listens **only while a device is paired** (or a QR is open): an unpaired Mac exposes nothing. Off in the Lab (`AppFlavor.isLab`).
- Devices (`PairedDevice`: id, name, secret, pairedAt, confirmedAt, lastSeenAt) live as one JSON item in the Keychain (`PhoneLinkDevices`, service `com.orchestrator.phonelink.<namespace>`); tests inject a `Registry`. A pairing nobody completes within 15 min is pruned.
- `beginPairing()` mints device id + secret, restarts the listener with the new PSK, returns the `LinkPairingCode` (QR JSON: `v, mac_id, mac_name, device_id, secret, port, hosts`). The device's first `meta/hello` confirms it (name = `UIDevice.current.name`) and clears `pendingPairing`. `forget(id)` drops the secret and closes its connection.
- Requests before a valid hello are refused. Vault verbs go to the store; `alarm/state` and `alarm/report` to `ReminderStore`; `pushAlarms` sends `alarm/apply` to every connected phone.
- UI: Settings → iPhone (`Views/Settings/PhoneLink/`): listener state, paired devices (connected / last synced, Forget…), Pair iPhone… (QR sheet that closes itself on the hello). Doctor: `integrations.phone-link`.

## Vault: `VaultHubStore` + `VaultSyncChannel`

- `<App Support>/<namespace>/phone-link.sqlite`: `EncryptedVaultEntry` rows (JSON blob, every sensitive field encrypted by the writing device — the hub never sees plaintext) + the KDF salt + ONE rev counter. Same semantics the Go bridge had (server-wins by rev, `list since_rev`), plus: a delete of an unknown id records a tombstone instead of failing (a device's pending delete always clears), metadata the Go server dropped (favorite, tags, last used, shared) survives, and `set_salt base_rev` lifts the counter.
- `VaultSyncChannel` is what `PasswordManagerViewModel` syncs through: on the Mac `hub.vaultChannel` (`HubVaultChannel`, the store in-process — so a phone edit lands even while the Mac's vault is locked and reaches it on unlock), on the phone `LinkClient`. A change from one side is a `vault/event` to the others.
- **Attachments** (files on entries) sync as their own objects in the same store (schema v2: `hub_attachments` + `hub_attachment_chunks`, same rev counter): `vault/attachment_list` (`since_rev`, only fully uploaded files), `attachment_put` (2 MiB chunks in order, chunk 0 restarts, the last mints the rev and sends `attachment_updated`), `attachment_get` (one chunk), `attachment_delete` (tombstone, bytes dropped, `attachment_deleted`; a later upload of that id is refused `deleted`). Bytes are sealed by the device; the hub never opens them. `VaultHubAttachmentTests`, `AttachmentSyncTests`.
- **Age keys and recipients** ride as ordinary `EncryptedVaultEntry` rows with `kind` set (`age_identity` / `age_recipient`; absent = a login), secret key in `password_encrypted`, sealed verbatim. The hub doesn't care about kind.
- **Seeding**: when the hub has no salt and the local vault is open, `pullFromLink` calls `seedLink`: salt with `base_rev = max(local revs, lastSeenRev)` (so a phone that synced through the old bridge sees every seeded row as newer), then every entry including tombstones, stamping local revs and `lastSeenRev`. `SeedLinkTests`.

## Phone: `LinkClient` (shared into the iOS target)

Actor; connects with backoff (`LinkBackoff`) while paired, says hello, fires `onlineEvents` after each hello (the app then pulls alarms + vault), exposes `statusModel` (`LinkStatus`). Pairing in `LinkPairingStorage` (secret in the Keychain, `AfterFirstUnlockThisDeviceOnly` so background refresh can read it). The iOS app reconnects on foreground and runs a `BGAppRefreshTask` (`com.valentineos.orchestratoriOS.sync`) that syncs alarms when iOS wakes it on the Mac's Wi-Fi. No APNs, no push entitlement.

Shared into iOS by file reference (`OrchestratoriOS/project.yml`): `LinkWire`, `LinkTransport`, `LinkPeer`, `LinkPendingRequests`, `LinkBackoff`, `LinkClient`, `VaultSyncChannel`, `AlarmModels`. Keep them platform-agnostic and free of other module imports. Mac-only: `PhoneLinkHub`, `PhoneLinkDevices`, `VaultHubStore`.

## Tests

`Tests/PhoneLinkTests`: framing, pairing code, backoff, `VaultHubStore`, and `PhoneLinkIntegrationTests` — a real hub and client over loopback (TLS-PSK handshake, hello, vault both ways with events, alarms Mac → phone, wrong secret refused, forget disconnects). `Tests/OrchestratorPasswordManagerTests/SeedLinkTests`.
