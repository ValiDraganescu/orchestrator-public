import SwiftUI

/// Menu-bar toggle that mirrors `NotificationSound.muted`. Used inside a
/// `CommandGroup` so the user can mute the Warcraft-peon chimes
/// (job-done / task-assigned) at the application level.
///
/// `@AppStorage` keeps the menu's checkmark in sync with the
/// `UserDefaults` value `NotificationSound.muted` reads at play time —
/// no manual `objectWillChange`, no notification plumbing.
public struct SoundsMenuToggle: View {
    @AppStorage("notificationSoundMuted") private var muted: Bool = false

    public init() {}

    public var body: some View {
        Toggle("Mute Agent Sounds", isOn: $muted)
    }
}
