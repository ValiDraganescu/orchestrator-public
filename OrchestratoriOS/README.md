# OrchestratoriOS

The iPhone companion: the password vault, reminder alarms, and a Weather tab (`OrchestratoriOS/Weather/CLAUDE.md`). It pairs with the Mac by QR code and syncs **straight with the Mac** over the local network — no server (`Sources/OrchestratorCore/PhoneLink/CLAUDE.md`, ADR 0012). It syncs while both are on the same Wi-Fi, or from anywhere with Away from home (Tailscale embedded in both apps, `Sources/OrchestratorTailnet/CLAUDE.md`): when the app is open, and when iOS lets it refresh in the background.

The target shares Swift source with the Mac via Xcode file references (not copies). Edits to `Sources/OrchestratorPasswordManager/...`, the shared files in `Sources/OrchestratorCore/PhoneLink/` or anything in `Sources/OrchestratorWeather/` reach iOS on the next build (a new file in `Sources/OrchestratorWeather/` after `xcodegen generate`). Those files gate `import OrchestratorCore` / `import OrchestratorShared` behind `#if canImport(...)` so they compile both as SwiftPM modules (Mac) and flat inside the iOS target.

## Build and install

- Xcode with the iOS 26 SDK; deploys to iOS 26 (AlarmKit).
- Tailscale's C library (Away from home): run `scripts/build-libtailscale.sh` from the repo root once (needs Go; `make build` on the Mac does it too). It writes the git-ignored `Vendor/libtailscale/CTailscale.xcframework` that `project.yml` links.
- `xcodegen` generates `OrchestratoriOS.xcodeproj` from `project.yml` (Nix, no Homebrew):

  ```sh
  cd OrchestratoriOS && nix-shell --packages xcodegen --run "xcodegen generate"
  xcodebuild -project OrchestratoriOS.xcodeproj -scheme OrchestratoriOS -destination 'generic/platform=iOS' -allowProvisioningUpdates build
  xcrun devicectl device install app --device <device id> <DerivedData>/Build/Products/Debug-iphoneos/OrchestratoriOS.app
  ```

The Simulator builds but can't pair (no camera, no local-network peer).

## First run

1. **Pair**: on the Mac, Settings → iPhone → Pair iPhone… shows a QR. The phone scans it (`LinkPairingCode`: the Mac's link id, name, this device's id, a 32-byte secret, the port and the Mac's addresses), stores the secret in the Keychain, connects and says hello. iOS asks for Local Network access the first time — allow it.
2. **Vault**: if the Mac has a vault, enter the same master password to adopt it (`connectToRemoteVault`); if neither has one, create it (Argon2id KDF). The vault lives at `Documents/vault/{header.json, vault.sqlite}`.
3. **Face ID**: offered after the first password unlock.
4. **Reminders**: allow alarms (AlarmKit) when asked; the Mac's reminders ring here like Clock alarms.

## Structure

```
OrchestratoriOS/
├── project.yml                 # xcodegen manifest (the shared files are listed here)
└── OrchestratoriOS/
    ├── App/                    # @main, AppState (LinkClient, vault VM, alarm sync), background refresh
    ├── Pairing/                # PairingView, QR scanner, VM
    ├── Vault/                  # Create / Connect / Unlock / List / Detail
    ├── Alarms/                 # PhoneAlarmSync (AlarmKit), AlarmsView
    ├── Tailnet/                # Away from home: TailnetAccess (the embedded Tailscale node, the link's route), TailnetView (the Away from Home tab)
    ├── Weather/                # Weather tab, iPhone-only parts (Lock Screen, notifier, root view, list, per-frame scene layers)
    ├── Support/Log.swift       # iOS log shim
    ├── Resources/{Info.plist, Assets.xcassets}
    └── OrchestratoriOS.entitlements
```

Shared in from the Mac sources: `PhoneLink/{LinkWire, LinkTransport, LinkPeer, LinkPendingRequests, LinkBackoff, LinkClient, VaultSyncChannel, AlarmModels}.swift`, `OrchestratorTailnet/{TailnetNode, TailnetPipe}.swift` (with the `CTailscale` xcframework), the password manager's `Database/`, `Keychain/`, `Models/`, `TOTP/`, `{PasswordManagerViewModel, VaultEntryCodec, PullMerge, SecureClipboard}.swift`, `Migration/CSVImporter.swift`, `CArgon2` (built as a static iOS framework), and the whole of `Sources/OrchestratorWeather/` (the Weather tab's model, scene, map and cards; its `Resources/Paintings/` folder is bundled as `Paintings/`). The widget extension takes a few of the weather files by name (`project.yml`).

Not linked: the Mac's AppKit views, `PasswordControlHandlers.swift` (the Mac control-socket surface), the Mac-only `PhoneLinkHub` / `VaultHubStore` / `PhoneLinkDevices`, and `OrchestratorCore/Log.swift` (iOS has its own `Log.info` shim).

## Background sync

`BGAppRefreshTask` `com.valentineos.orchestratoriOS.sync` (`UIBackgroundModes: fetch`): iOS wakes the app now and then; if the Mac is reachable it pulls the alarms and reports back. iOS picks the times. No push notifications, no push entitlement.

## Storage

| | Mac | iOS |
|---|---|---|
| Vault | `~/Library/Application Support/Orchestrator/vault/` | `Documents/vault/` |
| Pairing | Keychain `com.orchestrator.phonelink.<namespace>` (every paired device) | Keychain `com.orchestrator.link` (the Mac's secret) + UserDefaults `OrchestratorLinkPairedMac` |
| `lastBackground` key | `OrchestratorPasswordVaultLastBackground` | `OrchestratoriOSPasswordVaultLastBackground` |

## Auto-lock

5 minutes after the scene enters the background the vault locks (`handleAppDidResignActive` / `handleAppDidBecomeActive` on the shared VM, called from `onChange(of: scenePhase)`).
