# Browser extension does not talk to the Bridge server

The **Browser extension** reaches the **Vault** only via the **Native messaging host** on the same machine; it has no **Bridge client**. If the Mac app is not running, autofill simply fails — there is no bridge fallback.

The **Bridge server** is therefore zero-knowledge by construction: it stores `*_encrypted` blobs and never sees the master key or plaintext. The only keyholder on a user's machine is the local Mac (or, in future, iOS) app, which gates every fill with Touch ID. The bridge is an async sync backend, never a live autofill coordinator.

This is the architectural question that keeps coming up — competing managers (1Password, Bitwarden, LastPass) all let the extension reach the vault server directly, so "why doesn't ours?" is a natural ask. This ADR is the answer.

## Considered alternatives

- **Bridge holds keys or plaintext to answer `password_fill` directly.** Rejected. Destroys the zero-knowledge property; a bridge compromise becomes a full vault compromise. That's the threat model 1Password/Bitwarden have to spend enormous effort defending; not having it is a deliberate differentiator.
- **Bridge relays the autofill request to the Mac app's existing socket.** Rejected. Adds latency and a new failure mode (bridge down → no autofill on the same machine) in exchange for nothing the local native-messaging path doesn't already give us. Touch ID still has to happen on the Mac. The bridge would also become a live coordinator instead of an async sync backend, which expands its blast radius far beyond ciphertext storage.
- **Ship a local Bridge-client + native-messaging-host agent for Linux/Windows.** *Not* rejected — this is the right path for cross-machine autofill *when we want it*. It preserves zero-knowledge on the bridge and the single-keyholder property on the local machine: the agent becomes a Vault-keyholder peer of the Mac app, the bridge remains ciphertext-only, the extension keeps talking to a local native-messaging host. That work would be a separate PRD, not a modification of the extension's transport.

## Why this is hard to reverse

The bridge's zero-knowledge property is encoded across three sites: the Go server's storage layer (`bridge-server/internal/vault` — `*_encrypted` columns only), the **Bridge envelope** stream schema (no key-material or plaintext-bearing stream type), and the bearer-token model (per-device, HMAC-SHA256, no concept of "a bridge user with a master key"). Adding extension-→-bridge autofill would force either an end-to-end key-escrow mechanism on the bridge or a live Touch-ID-over-WebSocket dance back to the Mac — each of which is a multi-quarter rewrite of the bridge's threat model, not a feature addition. The current architecture also lets the bridge ship as a tiny static binary on distroless, a property worth keeping.
