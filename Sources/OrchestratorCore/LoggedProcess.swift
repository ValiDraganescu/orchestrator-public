import Foundation

/// Runs one subprocess to completion without blocking any thread: output goes
/// to a log file (no pipe buffer to fill), completion arrives through
/// `terminationHandler` (no `waitUntilExit`, which pumps the main run loop).
/// Shared by the video watcher (yt-dlp, ffmpeg, crv) and `ask_grok`.
public enum LoggedProcess {
    public struct Outcome {
        public var status: Int32
        public var timedOut: Bool
        public var logTail: String
    }

    /// The process could not be started (or its log could not be opened).
    public struct LaunchError: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    public static func run(_ executable: String, _ arguments: [String],
                    environment: [String: String], cwd: String? = nil,
                    log: String, append: Bool = false, stdout: String? = nil,
                    timeout: TimeInterval) async throws -> Outcome {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (log as NSString).deletingLastPathComponent,
                               withIntermediateDirectories: true)
        if !append || !fm.fileExists(atPath: log) { fm.createFile(atPath: log, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: log) else {
            throw LaunchError(message: "cannot write log \(log)")
        }
        defer { try? handle.close() }
        // The throwing API: the old `write(_:)` raises an Objective-C
        // exception on a full disk and aborts the app (2026-11-27).
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("$ \(([executable] + arguments).joined(separator: " "))\n".utf8))

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        proc.standardInput = FileHandle.nullDevice
        // `stdout` captures a tool's answer (ffprobe, `yt-dlp -J`) apart
        // from its diagnostics, which stay in the log.
        var stdoutHandle: FileHandle?
        if let stdout {
            fm.createFile(atPath: stdout, contents: nil)
            stdoutHandle = FileHandle(forWritingAtPath: stdout)
        }
        defer { try? stdoutHandle?.close() }
        proc.standardOutput = stdoutHandle ?? handle
        proc.standardError = handle

        let timedOut = TimeoutFlag()
        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            proc.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do {
                try proc.run()
            } catch {
                proc.terminationHandler = nil
                cont.resume(throwing: LaunchError(message: "cannot launch \(executable): \(error.localizedDescription)"))
                return
            }
            let pid = proc.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard proc.isRunning, proc.processIdentifier == pid else { return }
                timedOut.set()
                proc.terminate()
            }
        }
        return Outcome(status: status, timedOut: timedOut.value, logTail: tail(of: log))
    }

    /// Last lines of a log, with carriage-return progress bars collapsed to
    /// their final state.
    public static func tail(of path: String, lines: Int = 25) -> String {
        guard let data = FileManager.default.contents(atPath: path) else { return "" }
        let text = String(decoding: data.suffix(64 * 1024), as: UTF8.self)
        let cleaned = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.split(separator: "\r").last.map(String.init) ?? "" }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return cleaned.suffix(lines).joined(separator: "\n")
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }
}
