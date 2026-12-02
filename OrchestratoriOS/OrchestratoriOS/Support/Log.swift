import Foundation

/// iOS-side logger shim. The Mac app's `Log.swift` depends on
/// `OrchestratorShared.LogPath` (which we don't link into the iOS target),
/// so we provide an API-compatible iOS implementation that writes to
/// `Documents/orchestratorios.log`. The shared Keychain / Biometric code
/// only calls `Log.info(...)`, so matching that single surface is enough.
enum Log {
    static func info(_ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {
        let iso = ISO8601DateFormatter().string(from: Date())
        let msg = "[OrchestratoriOS] \(iso) \(file):\(line) \(message())\n"
        FileHandle.standardError.write(Data(msg.utf8))
        appendToFile(msg)
    }

    private static let fileLock = NSLock()

    private static func logPath() -> String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return (docs ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("orchestratorios.log").path
    }

    private static func appendToFile(_ line: String) {
        fileLock.lock()
        defer { fileLock.unlock() }
        guard let fp = fopen(logPath(), "a") else { return }
        fputs(line, fp)
        fclose(fp)
    }
}
