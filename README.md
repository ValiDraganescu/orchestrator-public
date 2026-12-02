# Orchestrator

A native macOS app for working with coding agents. Its core is a tree of terminal sessions per project: each session runs your login shell, Claude Code or Grok Build, and agents can spawn, message and review each other through the app. Around that core sit a few tools you can switch on or off.

| Tab | What it does |
|---|---|
| Projects | Terminals and agents per project, git worktrees, a file viewer with an editor, diffs, run configurations, project docs, a Postgres explorer. Always on. |
| Servers | Local dev servers and `*.localhost` subdomains over HTTPS. |
| Passwords | An encrypted local vault (Argon2id), browser autofill, age encryption. Syncs with the iPhone app. |
| Assistant | A personal assistant with reminders, dictation and a spoken voice, all on device. |
| Notes | Voice notes with screenshots. |
| Pull Requests | Review a GitHub pull request with an agent in its own worktree, then post the review. |
| Security | Watches your projects' dependencies for known vulnerabilities (CVE List, KEV, OSV). |
| Audio | A player for audio and video, with YouTube downloads. |
| Weather | Forecasts over painted scenes. |
| Wallpaper | A live wallpaper on every desktop: particle flows, nebulae, Lenia, a sea floor. |

Outside the tabs there is a launcher: ⌘Space in any app opens apps and files, calculates, and snaps the front window to a half, a third or a corner.

The first launch shows a tour where you choose which of these to keep. Settings ▸ Features changes it later.

This started as personal software, built for one machine. It is published as it is: expect rough edges, and paths or defaults that assume a setup like the author's.

## The two apps

- **Orchestrator (macOS)** is the app. Everything above lives there, and it works alone.
- **OrchestratoriOS (iPhone)** is an optional companion, in `OrchestratoriOS/`. It holds the same password vault, rings the Assistant's reminders as alarms, and has the Weather tab with widgets.

The iPhone pairs with the Mac by scanning a QR code and then syncs straight with it over the local network. There is no server and no account: the phone syncs only while both are on the same Wi-Fi, when the app is open or when iOS refreshes it in the background. The vault is encrypted on each device with your master password, and the Mac never receives it in plain text from the phone. The two apps share Swift code by file reference (the vault, the phone link, the weather model), so they are built from this one repository.

A browser extension (`extension/`, Chrome and Firefox) adds password autofill from the vault. See `extension/README.md`.

## Install the macOS app

**Download** (Apple silicon, macOS 26): get `Orchestrator-<version>.zip` from the [latest release](https://github.com/ValiDraganescu/orchestrator-public/releases/latest), unzip it and drag `Orchestrator.app` to Applications. It is signed and notarized. It does not update itself: download the next release to update.

Or build it from source.

**You need**

- A Mac with macOS 26. Apple silicon for dictation and the spoken voice; the rest runs on Intel.
- Xcode 26 (Swift 6.2 toolchain).
- git.
- For agents: [Claude Code](https://claude.com/claude-code) (`claude`) on your PATH, logged in. Grok Build (`grok`) is optional.
- Optional, per feature: `gh` (Pull Requests), Node.js (project tooling), `jq` (the Bash safety hook).

**Build and install**

```sh
git clone https://github.com/ValiDraganescu/orchestrator-public.git
cd orchestrator-public
make codesign-setup   # once, only if you have no Apple Development certificate
make install
```

`make install` builds a release app, signs it, installs it to `/Applications/Orchestrator.app` and opens it.

**About signing.** The app keeps secrets in your login keychain and needs macOS permissions (microphone, accessibility). Both are tied to the app's signature, so a stable signing identity keeps them across rebuilds:

- If Xcode has given you an "Apple Development" certificate (sign in to Xcode with any Apple ID, free accounts included), `make install` finds and uses it.
- With several such certificates, name one in a `local.mk` file at the repo root: `DEV_IDENTITY := Apple Development: Your Name (ABCDE12345)`.
- With none, `make codesign-setup` creates a self-signed "Orchestrator Dev" identity. It works, with more keychain prompts after a rebuild.
- `make install ALLOW_ADHOC=1` signs ad hoc. Every rebuild then asks for the keychain and the permissions again.

**First launch.** The welcome tour lists the tools your chosen features need and tells you what is missing. Settings ▸ Doctor shows the same list at any time. The voice models (about 1 GB in all) download only if you ask for them or use the feature.

To update: `git pull && make install`.

## Install the iPhone app

The iPhone app is not on the App Store. You build it with Xcode and install it on your own phone, which needs an Apple ID in Xcode (a free one works; the app then has to be reinstalled every 7 days).

**You need**

- An iPhone on iOS 26.
- Xcode 26 with the iOS 26 SDK.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen).

**Make it yours first.** The project is set up for the author's Apple team. In `OrchestratoriOS/project.yml` change:

- `DEVELOPMENT_TEAM` to your team ID;
- `bundleIdPrefix` and every `PRODUCT_BUNDLE_IDENTIFIER` from `com.valentineos` to a prefix of your own.

Then replace `com.valentineos` in the same way everywhere else it appears: the two `.entitlements` files and `Resources/Info.plist` under `OrchestratoriOS/`, and the identifiers in `OrchestratoriOSApp.swift`, `WeatherNotifier.swift` and `Sources/OrchestratorWeather/Model/WeatherShared.swift` (`grep -r com.valentineos OrchestratoriOS Sources` lists them all).

**Build and install**

```sh
cd OrchestratoriOS
xcodegen generate
open OrchestratoriOS.xcodeproj
```

In Xcode pick the `OrchestratoriOS` scheme and your iPhone, then Run. The Simulator builds the app but cannot pair with a Mac.

**Pair it with the Mac**

1. Put both on the same Wi-Fi.
2. On the Mac: Settings ▸ iPhone ▸ Pair iPhone… shows a QR code.
3. On the iPhone: scan it, and allow Local Network access when iOS asks.
4. Vault: if the Mac already has a vault, enter its master password on the phone. If neither has one, create it on either.
5. Allow alarms when asked, so the Mac's reminders ring on the phone.

More detail is in `OrchestratoriOS/README.md`.

## Working on the code

- `swift build` or `make build` compiles. `make lint` runs the project's grep rules.
- `make lab` builds Orchestrator Lab, a second copy of the app that runs beside the installed one on a copy of your projects. Try changes there.
- `CLAUDE.md` is the map of the codebase, with a pointer to the write-up of each feature. `ARCHITECTURE.md` and `docs/` hold the longer documents.
- The `Tests/` folder is kept, but the tests are no longer run or maintained.

## License

MIT. See [LICENSE](LICENSE). Code under `Vendor/` keeps its own licenses.
