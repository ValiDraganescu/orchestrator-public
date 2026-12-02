import Foundation
import OrchestratorShared

/// App-side logger. Writes a single timestamped line to both stderr (handy
/// when launched from `swift run`) and the GUI log file at
/// `~/Library/Application Support/Orchestrator/logs/orchestrator.log` — the
/// latter is the only place messages survive when the `.app` is launched
/// via Finder / `open` (launchd swallows stderr).
public enum Log {
    public static func info(_ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {
        let iso = ISO8601DateFormatter().string(from: Date())
        let msg = "[Orchestrator] \(iso) \(file):\(line) \(message())\n"
        try? FileHandle.standardError.write(contentsOf: Data(msg.utf8))
        appendToFile(msg)
    }

    private static let fileLock = NSLock()

    private static func appendToFile(_ line: String) {
        fileLock.lock()
        defer { fileLock.unlock() }
        let path = LogPath.appLog()
        guard let fp = fopen(path, "a") else { return }
        fputs(line, fp)
        fclose(fp)
    }
}
