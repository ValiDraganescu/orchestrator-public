import Foundation
import OrchestratorShared

// Where this process keeps its settings and files. The Orchestrator app starts
// it with FLOW_SUITE and FLOW_HOME (one pair per app flavour, so the Lab and
// the daily driver never share settings); started bare, it uses the names the
// standalone Flow Wallpaper app used.

/// The UserDefaults domain of the settings, and the channel the app's commands arrive on.
let flowSuite = ProcessInfo.processInfo.environment[WallpaperWire.channelEnv] ?? "local.flowwallpaper"
let flowDefaults: UserDefaults = UserDefaults(suiteName: flowSuite) ?? .standard

/// The standalone app's folder in Application Support.
let flowLegacyHome = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FlowWallpaper")
/// Saved scenes, the desktop stills and the state file.
let flowHome: URL = ProcessInfo.processInfo.environment[WallpaperWire.homeEnv].map { URL(fileURLWithPath: $0) } ?? flowLegacyHome

/// Folders whose pictures are stills of a wallpaper, never the user's own desktop picture.
let flowStillFolders: Set<URL> = [flowHome.standardizedFileURL, flowLegacyHome.standardizedFileURL]

/// This executable. Not `Bundle.main.executableURL`, which answers with the bundle's main
/// executable whatever binary of the bundle is running.
let flowExecutable: URL? = {
    var size = UInt32(0)
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
    return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
}()
