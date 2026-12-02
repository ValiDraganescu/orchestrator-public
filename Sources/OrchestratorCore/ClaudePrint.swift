import Foundation

/// One headless `claude -p` run with `input` on stdin, for app-side helpers
/// that need a model answer (note titles, worktree icons, PR review summaries).
///
/// Not `--bare`: it blocks keychain reads, which breaks the OAuth
/// subscription login (see `summariseViaClaude` in `orc`). Instead the run
/// happens in an empty scratch directory (no project settings, hooks or
/// CLAUDE.md); callers pass `--tools ""`, `--strict-mcp-config` and
/// `--no-session-persistence` in `arguments`.
public enum ClaudePrint {
    /// The reply on stdout. Nil when `claude` is missing, or the run fails
    /// or times out (logged under `label`). Never blocks the caller's thread.
    public static func run(arguments: [String], input: String, timeout: TimeInterval, label: String) async -> String? {
        guard let claude = ClaudeBinary.resolve() else {
            Log.info("\(label): claude CLI not found")
            return nil
        }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: runBlocking(claude: claude, arguments: arguments, input: input,
                                                   timeout: timeout, label: label))
            }
        }
    }

    private static func runBlocking(claude: String, arguments: [String], input: String,
                                    timeout: TimeInterval, label: String) -> String? {
        let scratch = (NSTemporaryDirectory() as NSString).appendingPathComponent("orchestrator-claude-print")
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: claude)
        proc.arguments = arguments
        proc.currentDirectoryURL = URL(fileURLWithPath: scratch)
        var env = ProcessInfo.processInfo.environment
        // Our SessionStart / Stop hooks key off this; a one-shot run is not a session.
        env.removeValue(forKey: "ORCHESTRATOR_SESSION_ID")
        if let path = Shell.loginShellPATH() { env["PATH"] = path }
        proc.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr
        do {
            try proc.run()
        } catch {
            Log.info("\(label): cannot launch claude: \(error)")
            return nil
        }

        // Drain both pipes while the child runs (a full pipe buffer would
        // block it), and feed stdin on its own thread for the same reason.
        let group = DispatchGroup()
        var out = Data(), err = Data()
        DispatchQueue.global().async(group: group) { out = stdout.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: group) { err = stderr.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async {
            // Throwing API: claude exiting early is EPIPE (SIGPIPE is
            // ignored, `ProcessHygiene`), which `write(_:)` raises as an
            // Objective-C exception.
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let watchdog = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        group.wait()
        proc.waitUntilExit()
        watchdog.cancel()

        guard proc.terminationStatus == 0 else {
            let message = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Log.info("\(label): claude exited \(proc.terminationStatus): \(message.prefix(300))")
            return nil
        }
        return String(decoding: out, as: UTF8.self)
    }
}
