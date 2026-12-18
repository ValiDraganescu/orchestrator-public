import Foundation
import OrchestratorShared

/// The Sea Floor wallpaper, live, for the extension's camera background (Vanish Cam on Google Meet).
///
/// On `wallpaper_stream` the host starts the wallpaper helper of its own app bundle with `--stream` and gives it
/// this process's stdout: the helper writes the frames as native messages itself (`Sources/FlowWallpaper/Stream.swift`),
/// so nothing is copied here. The extension opens a port of its own for this; when it closes the port (stdin ends)
/// the helper is stopped, and when the helper ends the port closes. The app need not be running.
extension NativeHost {

    /// Returns only when the stream could not be started, with the reason.
    static func streamWallpaper(_ json: [String: Any]) -> String {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/FlowWallpaper.app/Contents/MacOS/FlowWallpaper")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return "This Orchestrator has no wallpaper helper." }
        func int(_ key: String, _ def: Int, _ range: ClosedRange<Int>) -> Int {
            min(max((json[key] as? NSNumber)?.intValue ?? def, range.lowerBound), range.upperBound)
        }
        let width = int("width", 1280, 320...1920), height = int("height", 720, 180...1080), fps = int("fps", 30, 5...30)
        let megabits = Double(width * height) / Double(1280 * 720) * 4
        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true).appendingPathComponent("Wallpaper", isDirectory: true)
        let p = Process()
        p.executableURL = helper
        p.arguments = ["--stream", "--width", "\(width)", "--height", "\(height)", "--fps", "\(fps)", "--megabits", "\(megabits)"]
        var env = ProcessInfo.processInfo.environment
        // (the wallpaper's own settings: the same scene as on the desktop; the hour and the weather too, unless the
        // asker names them: `hour` in tenths of the sun's day (120 midday), `weather` 0 clear … 3 storm, as FLOW_HOUR /
        // FLOW_WEATHER, which win over the settings for the helper's whole life)
        if let h = (json["hour"] as? NSNumber)?.intValue, (0...240).contains(h) { env["FLOW_HOUR"] = "\(h)" }
        if let w = (json["weather"] as? NSNumber)?.intValue, (0...3).contains(w) { env["FLOW_WEATHER"] = "\(w)" }
        env[WallpaperWire.channelEnv] = "com.orchestrator.wallpaper.\(AppSupportNamespace.name)"
        env[WallpaperWire.homeEnv] = home.path
        p.environment = env
        // (its stdin: where a finger is held up in the call, a line each; Stream.swift)
        let words = Pipe()
        signal(SIGPIPE, SIG_IGN)
        p.standardInput = words
        p.standardOutput = FileHandle.standardOutput
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in
            log("wallpaper stream: helper ended, status \(p.terminationStatus)")
            exit(0)
        }
        do { try p.run() } catch { return "The wallpaper helper did not start: \(error.localizedDescription)" }
        log("wallpaper stream: \(width)x\(height) at \(fps), helper pid \(p.processIdentifier)")
        // From here stdout is the helper's. Wait for the port to close; `wallpaper_lure` is passed on to the helper,
        // whatever else arrives is not answered.
        while let data = readMessage() {
            guard let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], m["event"] as? String == "wallpaper_lure" else { continue }
            var line = "lure off\n"
            if let x = (m["x"] as? NSNumber)?.doubleValue, let y = (m["y"] as? NSNumber)?.doubleValue, m["off"] == nil {
                line = String(format: "lure %.4f %.4f\n", x, y)
            }
            try? words.fileHandleForWriting.write(contentsOf: Data(line.utf8))
        }
        p.terminationHandler = nil
        p.terminate()
        log("wallpaper stream: port closed, helper stopped")
        exit(0)
    }
}
