# The phone link reaches the Mac away from home over an embedded Tailscale node

**Status:** Accepted (2026-12-14). Amends [ADR 0012](0012-phone-link-replaces-bridge-server.md), which limited the link to the Mac's Wi-Fi.

ADR 0012 made the Mac the server and accepted that the phone syncs only on the Mac's network. The user now wants the phone to reach the Mac from anywhere (first for voice chat with agent terminals). The Mac sits behind a home router with a private address, so something has to give the phone a route to it.

## Options weighed

| Option | Why not |
|---|---|
| Port forwarding on the router | Exposes a port to the internet and depends on the home IP; TLS-PSK keeps strangers out, but the port can be scanned and flooded. |
| A relay of ours (a Worker both sides dial out to) | Hosting again, which ADR 0012 removed. |
| The Tailscale apps on both devices | Works with no code (the QR already carries every IPv4 of the Mac, a tailnet address included), but two more apps to install and a VPN on the phone. |
| **Tailscale embedded in both apps (libtailscale, userspace tsnet)** | Chosen. No other app, no VPN, no Network Extension. |

## Decisions

- **libtailscale as a static xcframework** (`scripts/build-libtailscale.sh`, git-ignored output), wrapped by `TailnetNode`; only the app links it, never `orc`.
- **Log upload compiled out** (`ts_omit_logtail`): Tailscale's coordination server sees the two devices and their keys, as with any Tailscale device, but receives no logs from them.
- **Off by default, on per device** (Settings → iPhone → Away from home on the Mac, its own Away from Home tab on the phone), each signed in to the user's Tailscale account through Tailscale's login page.
- **The link's own security is unchanged**: TLS-PSK and `meta/kex` run end to end inside the tunnel; Tailscale carries ciphertext. The Mac forwards tailnet connections to the hub's loopback port; the phone hands `NWConnection` a one-shot loopback listener spliced onto a tailnet dial.
- **The phone learns the address from the Mac** (hello reply, `meta/event`), so no re-pairing.

## Consequences

- A third-party coordination service (Tailscale's) is now in the path when the feature is on. Self-hosting it (Headscale) would be hosting again; not done.
- The phone's node runs only while the app runs: open, or awake in a background refresh. Closed-app delivery away from home is no better than at home.
- Both apps grow by the Go runtime and tsnet (~27 MB static archive a slice before linking). Building needs Go.
- The Mac app loads the Go runtime at launch even with the feature off (a c-archive initializes at load).
