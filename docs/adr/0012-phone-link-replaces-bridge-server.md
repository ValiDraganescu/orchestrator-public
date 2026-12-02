# The iPhone syncs straight with the Mac; the bridge server is gone

**Status:** Accepted (2026-10-25).

The iPhone app synced the vault and got reminder alarms through a Go server (`bridge-server/`, on Coolify) that also pushed alarms through APNs and relayed the reMarkable tablet's terminal requests. Running it took a host, a domain with TLS, two hand-made secrets, an admin token and an APNs key — and that key can only come from the iOS app's developer team, so nobody else could get alarm pushes from a bridge they host. The iPhone app now does two things (vault, reminders); phone terminals and the reMarkable client are retired.

## Options weighed

| Option | Why not |
|---|---|
| Keep the hosted bridge | The setup above; APNs works for its owner only. |
| iCloud (CloudKit private database + subscriptions) | Needs the iCloud entitlement and a provisioning profile in the Mac build, ties every user to an Apple developer team's container, and a full iCloud refuses writes. Apple carries the data. |
| Web Push (VAPID, no developer key) | Only Home Screen web apps can subscribe; a native app or its web view can't (Apple DTS, July 2024; still true in iOS 26). |
| A push relay holding the APNs key | Someone hosts it. |
| **The Mac is the server, local network only** | No hosting and no keys; works while both are on the same Wi-Fi. Chosen. |

## Decisions

- **TLS-PSK over TCP, Bonjour-advertised, one key per paired device** from the pairing QR. No certificates, nothing to install. WebSocket over TLS-PSK doesn't connect in Network.framework, so messages are length-prefixed JSON.
- **The Mac holds a ciphertext hub store** (`VaultHubStore`) with the old server's rev semantics. The Mac's own vault syncs into it in-process through the same `VaultSyncChannel` the phone uses over the network, so one sync path runs on both devices and a phone edit lands while the Mac's vault is locked.
- **First run seeds the hub from the Mac's vault**, numbering rows above every rev either device holds from the old bridge, so an already-synced phone takes the seeded rows without a reset.
- **Alarms go Mac → phone directly** (`alarm/apply` to a connected phone; the phone pulls `alarm/state` on every connect, foreground and background refresh). AlarmKit rings them locally, so the phone only has to hear about an alarm before it fires.
- The Go server, the reMarkable client, phone terminals, APNs and the relay are deleted, not kept as options.

## Consequences

- The phone syncs only on the Mac's Wi-Fi. Away from it with the app closed, a short-notice alarm can reach the phone late; nothing arrives through anyone else's server. Local Push Connectivity (an iOS extension iOS keeps connected on chosen Wi-Fi networks) is the next step if closed-app delivery at home matters.
- The Mac app needs Local Network permission (macOS 15+ asks once) and listens on the LAN while a device is paired.
- Before the switch: the Mac vault, the phone vault and the server's encrypted copy were backed up under `<App Support>/Orchestrator/vault/*pre-phone-link*`.
