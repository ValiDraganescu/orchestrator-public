# Remote control of the paired iPhone (dev tool)

Lets an agent drive the real iPhone from the Mac: iPhone Mirroring is switched off in the EU, so this uses XCUITest instead.

- `RemoteControl.swift` is a UI test (scheme `OrchestratorRemote`, runner `com.valentineos.orchestratoriOS.remote.xctrunner`) that loops for up to 3 h, running commands: `tap` / `longpress` / `swipe` (points, screen coordinates), `type` (into `app`), `launch` / `app` (bundle id), `home`, `lock` (also wakes), `taplabel`, `tree` (the current app's accessibility tree), `wait`, `quit`. After each command it answers with a screenshot (JPEG in points) or text.
- Transport is files in the runner's Documents, moved with `devicectl device copy` over the developer connection (about 2.5 s per command). Wi-Fi doesn't work: iOS never offers a UI-test runner the Local Network permission.
- Start it:
  - `xcodebuild build-for-testing -scheme OrchestratorRemote -destination id=<udid> -allowProvisioningUpdates -derivedDataPath build/remote`
  - then `xcodebuild test-without-building … &`, in the background
- Drive it with `Tools/remote.sh '{"op":"tap","x":200,"y":400}' <out-prefix>`.
- Needs the phone unlocked; it stops working once the phone locks.
- Never touch the vault, payments or messages through it.
