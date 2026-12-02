import AppKit

/// The standalone Flow Wallpaper app (`~/Applications/FlowWallpaper.app`
/// with a login agent). While it runs it draws its own desktop windows
/// under or over the app's, so the Wallpaper tab offers to retire it.
enum WallpaperStandalone {
    static let label = "local.flowwallpaper"

    static var loginAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isPresent: Bool {
        FileManager.default.fileExists(atPath: loginAgent.path)
            || !NSRunningApplication.runningApplications(withBundleIdentifier: label).isEmpty
    }

    /// Stops the login agent's process, moves the agent's plist to the
    /// Trash (so it does not come back at the next login) and asks any copy
    /// started by hand to quit. The app itself is left where it is.
    static func retire(log: String) async {
        _ = try? await LoggedProcess.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"],
                                         environment: ProcessInfo.processInfo.environment, log: log, timeout: 15)
        if FileManager.default.fileExists(atPath: loginAgent.path) {
            try? FileManager.default.trashItem(at: loginAgent, resultingItemURL: nil)
        }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: label) { app.terminate() }
        try? await Task.sleep(nanoseconds: 700_000_000)
    }
}
