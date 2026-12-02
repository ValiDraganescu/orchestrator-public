import SwiftUI

/// View → Debug Mode: shows surfaces that are for diagnosing the app
/// rather than using it (the Projects tab's Channel / Run Sessions pane).
/// Off by default; a per-user preference in `UserDefaults`.
enum DebugMode {
    static let key = "debugMode"
}

/// The View-menu toggle.
struct DebugModeMenuToggle: View {
    @AppStorage(DebugMode.key) private var debugMode = false

    var body: some View {
        Toggle("Debug Mode", isOn: $debugMode)
    }
}
