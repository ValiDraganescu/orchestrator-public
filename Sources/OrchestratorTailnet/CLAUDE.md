# Away from home: the phone link over an embedded Tailscale node

The phone link (`Sources/OrchestratorCore/PhoneLink/CLAUDE.md`) works on the Mac's local network. Away from home lets a paired iPhone reach the Mac from any network over the user's own tailnet, with **Tailscale compiled into both apps**: no Tailscale app, no VPN, no Network Extension. Decision: [ADR 0013](../../docs/adr/0013-phone-link-over-embedded-tailscale.md).

## The library: `CTailscale`

- [libtailscale](https://github.com/tailscale/libtailscale) (Go `tsnet` behind a C API, `tailscale.h`) built as static archives by `scripts/build-libtailscale.sh` into `Vendor/libtailscale/CTailscale.xcframework` (git-ignored, ~27 MB a slice: macOS arm64, iOS arm64, iOS Simulator arm64). `make build` / `app` / `run` run the script first (target `libtailscale`); it does nothing once the framework matches the pinned commit, tags and slices (`.commit` stamp). Bump `COMMIT` on purpose, then `FORCE=1`. Needs Go (the toolchain `go.mod` names is fetched by `go`).
- **Built with `ts_omit_logtail`**: tsnet otherwise uploads its logs to `log.tailscale.io`. With the tag the upload code is gone (no `log.tailscale.io` string in the archive). The Mac's node logs to `<App Support>/<namespace>/logs/tailscale.log`; the phone's discards its log. tsnet still prints a few lines (state path, "To start this tsnet server … go to: <login URL>" every 5 s while signed out) with Go's `log.Printf` to stderr.
- **Only the app links it.** `OrchestratorTailnet` is a dependency of the `Orchestrator` executable alone. `orc` (run by every hook) and the test targets never load the Go runtime, which a c-archive starts at load time. Check: `nm .build/release/orc | grep -c tailscale` is 0.
- The iPhone links the same xcframework (`project.yml`: `framework: ../Vendor/libtailscale/CTailscale.xcframework`, `embed: false`, plus `libresolv.tbd`). The app target excludes x86_64 for the Simulator: the framework has an arm64 Simulator slice only.

## Shared files (Mac + iPhone by file path)

- `TailnetNode`: one node in this process. `init(directory:hostname:logFile:)`, `start()` (returns at once; a node with no login starts an interactive one), `status()` (`tailscale_status_json`, the in-memory LocalAPI, which keeps working after iOS suspends the app; parsed to `BackendState`, `AuthURL`, `TailscaleIPs`, `CurrentTailnet.Name`, `Self.DNSName`, `Health`), `listen(port:)` / `accept`, `dial(host:port:)`, `close()`. Every network call blocks: off main. `hostname(deviceName:suffix:)` → `orchestrator-<slug>` (`-lab` in the Lab).
  - The log fd goes to Go as a `dup`: Go wraps it in an `os.File` that closes it when collected.
  - `tailscale_dial` has no timeout of its own; the phone races it (8 s) and closes a late connection.
- `TailnetPipe`: libtailscale's connections are socketpair ends, and the link's transport (Network.framework, TLS-PSK) only dials real TCP endpoints. `splice` copies both ways on two threads (the first side to end shuts both down, the second closes them, so no fd is reused under a blocked read); `connectLoopback`, `listenLoopback` + `acceptOnce` (a one-shot listener on 127.0.0.1). Every socket gets `SO_NOSIGPIPE`: the Go runtime passes a SIGPIPE on a non-Go thread to the default action, which kills the process (the Mac app also ignores SIGPIPE, `ProcessHygiene`).

The pipes only ever carry the link's TLS records: the TLS-PSK handshake and `meta/kex` run end to end between the phone's `LinkClient` and the Mac's `PhoneLinkHub`, inside Tailscale's WireGuard tunnel.

## Mac: `PhoneLinkRemote` (`.shared`, Mac only)

- Settings → iPhone → Away from home (`Views/Settings/PhoneLink/PhoneLinkRemoteSection.swift`): toggle (`UserDefaults` `OrchestratorPhoneLinkRemoteEnabled`, off by default), Sign In… (opens the node's `AuthURL`), "On your tailnet as 100.x (name) · tailnet", Tailscale's health warnings, Sign Out… (stops the node and deletes its state: a new login, a new address), Try Again on a failure.
- Started at launch after `PhoneLinkHub.shared.start()` (`OrchestratorApp`). State in `<App Support>/<namespace>/tailscale/` (`tailscaled.state` holds the node key: the address stays across launches and reinstalls).
- Polls `status()` (1 s while starting or signed out, 5 s while running). Once running with an IPv4 it listens on the tailnet at `tailnetPort` (47611) and forwards each connection to `127.0.0.1:<hub port>` (the hub's `NWListener` takes loopback too), then sets `PhoneLinkHub.setRemoteEndpoint(host: ip, port: 47611)`. A `generation` counter drops results from a node that was torn down meanwhile.
- **The Lab runs the node** (own state under `OrchestratorLab/`, hostname `…-lab`) but its hub never listens (`docs/architecture/lab.md`), so no phone can use it there. The pane says so.

## Wire (in `LinkWire.swift`, additive)

- `LinkHelloResult.remote: LinkRemoteEndpoint? {host, port}`: the hello reply carries the Mac's tailnet address while it has one.
- `meta/event` `LinkRemoteNotice {remote?}`: `PhoneLinkHub.setRemoteEndpoint` tells every connected phone when the address appears, changes or goes. Old phones ignore it (their `onEvent` reads `vault` only); an old Mac sends none.

## Phone

- `LinkClient` (shared): `Config.remote` (kept in `LinkPairingStorage` as an optional field), updated from the hello and the event and published on `configChanges` (the app saves it). `setRemoteRoute(_:)` takes the app's route. An attempt tries Bonjour, then the tailnet route (when `remote` is set and a route is installed), then the QR's LAN addresses. Bonjour and the LAN addresses are skipped when `NWPathMonitor` says the phone has neither Wi-Fi nor wired (they could only time out). `LinkStatusModel.overTailnet` / `remoteOffered`.
- `OrchestratoriOS/Tailnet/TailnetAccess` (`@MainActor`): the node (`Application Support/tailscale/`, excluded from backups so a restore doesn't clone the node key), toggle `OrchestratorTailnetEnabled`, states like the Mac's, `becameActive()` restarts a node that stopped saying Running while the app was suspended. `TailnetEngine.route` waits up to 12 s for Running, dials the Mac, opens a one-shot loopback listener and returns `127.0.0.1:<port>` for `NWConnection`; a failed dial restarts the node (at most once a minute).
- The **Away from Home tab** (`OrchestratoriOS/Tailnet/TailnetView`, fourth tab, globe): the link's status ("Connected to <Mac> over Tailscale" when it goes that way, the same row as the Reminders tab's), a hint until the Mac has offered its address (turn it on on the Mac, open the app once on its Wi-Fi), the switch, Sign In to Tailscale, the phone's tailnet address, Sign Out, Try Again; pull to reconnect. Debug builds open it unpaired in the Simulator with `-TabsUnpaired -InitialTab away`.
- The node lives only while the app runs (no Network Extension): open, or awake in a background refresh (`BackgroundSync`, which now also reaches the Mac this way).

## Checked (2026-12-14)

- Scratch harness against the built archive: the pipe round trip, and a fresh node in NeedsLogin with an `AuthURL` within 1 s.
- Lab: with the setting on, the node starts at launch, `tailscale.log` shows the auth URL received, Settings → iPhone shows "Sign in to put this Mac on your tailnet." with Sign In…. Not signed in (needs the user's account).
- iPhone app in a Simulator (`-WeatherOnly`, setting on): it launches with the Go runtime linked, the node starts as `orchestrator-iphone-air` and gets a login URL.
- Not yet checked: both devices signed in, and a real iPhone syncing over the tailnet off the Mac's Wi-Fi. That needs the daily driver (`make install`) and the phone app installed.
