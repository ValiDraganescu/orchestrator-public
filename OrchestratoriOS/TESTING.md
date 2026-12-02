# On-device test round — pairing, vault, reminders (HITL)

Runs on **your iPhone** with Orchestrator running on the Mac, both on the same Wi-Fi. About 10 minutes. Every "expect" line that fails is a bug report: the step number, what you saw, and whether the Mac app was running.

## Prerequisites

1. A physical iPhone on iOS 26 (the Simulator can't pair).
2. The Mac app installed from this branch (`make install`).
3. The phone app built and installed (README → Build and install).

## Pair

4. On the Mac: **Settings → iPhone → Pair iPhone…**.
   - Expect: a QR and "Waiting for the iPhone…". The status line above shows "Listening on this Mac's network (port …)". macOS may ask once to allow local network access — allow it.
5. On the phone: open the app → **Scan QR code** → point it at the Mac.
   - Expect: iOS asks for Local Network access the first time (allow), then "Connecting to <Mac>…", then the Vault and Reminders tabs. On the Mac the sheet turns into "Paired with <iPhone>" and the device is listed as "Connected now".
   - Report: an error under the button, the Mac sheet never changing, or the device not appearing on the Mac.

## Vault

6. If the phone already had a vault from the old bridge: unlock it.
   - Expect: entries the Mac has and the phone didn't (e.g. `identity.dataspace.copernicus.eu`) appear within a few seconds.
7. Edit an entry on the phone, then look on the Mac (unlocked).
   - Expect: the change on the Mac within a couple of seconds.
8. Edit an entry on the Mac.
   - Expect: the change on the phone within a couple of seconds while the app is open.
9. Lock the Mac's vault, edit on the phone, unlock the Mac.
   - Expect: the phone's edit is there after unlocking.

## Reminders

10. Ask the assistant on the Mac for a reminder in 5 minutes, with the phone app open.
    - Expect: the agent's message says "Scheduled on <iPhone>"; the reminder appears under Upcoming; the alarm rings on the phone at the time.
11. Close the phone app (swipe it away is fine), set another reminder on the Mac, then open the app again.
    - Expect: the Mac's message says the iPhone isn't connected and will pick it up; on opening, the reminder appears within a few seconds and rings at the time.

## Away from the Mac

12. Turn Wi-Fi off on the phone, open the app.
    - Expect: Reminders shows "Not connected — syncs when you're on the Mac's Wi-Fi"; already-scheduled alarms still ring; the vault still unlocks and reads.
13. Turn Wi-Fi back on.
    - Expect: "Connected to <Mac>" within a few seconds, no restart needed.

## Forget

14. On the Mac: Settings → iPhone → Forget… on the phone.
    - Expect: the phone shows "Not connected" and can't reconnect; pairing again with a new QR works.
