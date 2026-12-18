import Foundation
import OrchestratorCore
import OrchestratorShared

/// Every subprocess of the inventory (`docker`, `nix-store`, `brew`) runs
/// through here: `LoggedProcess` (log file, `terminationHandler`, timeout)
/// with stdout captured to a file and read back. Executables are located
/// by probing well-known paths and then `PATH`; a test points `searchPaths`
/// at a directory of fake scripts.
public struct ToolRunner: Sendable {
    public struct Output: Sendable {
        public var status: Int32
        public var timedOut: Bool
        public var stdout: Data
        public var logTail: String
        public var text: String { String(decoding: stdout, as: UTF8.self) }
        public var ok: Bool { status == 0 && !timedOut }
    }

    /// Directories searched before `PATH`, in order.
    public var searchPaths: [String]
    /// `PATH` entries searched after `searchPaths`.
    public var pathEntries: [String]
    /// Where logs and captured stdout go.
    public var logDirectory: String
    public var environment: [String: String]

    public init(searchPaths: [String]? = nil, pathEntries: [String]? = nil, logDirectory: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home = NSHomeDirectory()
        self.searchPaths = searchPaths ?? [
            "/usr/local/bin", "/opt/homebrew/bin", "\(home)/.docker/bin", "/Applications/Docker.app/Contents/Resources/bin",
            "\(home)/.nix-profile/bin", "/nix/var/nix/profiles/default/bin", "/run/current-system/sw/bin",
            "/usr/bin", "/bin",
        ]
        self.pathEntries = pathEntries ?? (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        self.logDirectory = logDirectory ?? ToolRunner.defaultLogDirectory()
        self.environment = environment
    }

    /// `<App Support>/<namespace>/security/logs`.
    public static func defaultLogDirectory() -> String {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("security/logs", isDirectory: true).path
    }

    /// The first executable named `name` in `searchPaths` then `PATH`.
    public func locate(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in searchPaths + pathEntries {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Runs `executable` with `arguments`; `label` names the log file. Each
    /// run gets its own files: runs start concurrently (one delta per
    /// checkout), and two sharing a stdout file read each other's output (a
    /// lockfile missing from a delta's base reads as every package in it
    /// brought in). A successful run's log goes; a failure's stays.
    /// `probe`: the run asks a question whose "no" is a non-zero exit
    /// (`check-ignore` with nothing ignored, `merge-base` with no common
    /// history, a file missing at a commit), so its log goes too unless it
    /// timed out. Without it, every periodic branch delta left logs behind
    /// (201,760 files on 2026-12-14; knowledge `fsevents-calls-block-main`).
    public func run(_ executable: String, _ arguments: [String], label: String, timeout: TimeInterval,
                    probe: Bool = false) async throws -> Output {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let safeLabel = String(label.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        let name = "\(safeLabel)-\(stamp)-\(UUID().uuidString.prefix(8))"
        let log = (logDirectory as NSString).appendingPathComponent("\(name).log")
        let stdout = (logDirectory as NSString).appendingPathComponent("\(name).out")
        defer { try? FileManager.default.removeItem(atPath: stdout) }
        let outcome = try await LoggedProcess.run(executable, arguments, environment: environment,
                                                  log: log, stdout: stdout, timeout: timeout)
        let data = FileManager.default.contents(atPath: stdout) ?? Data()
        let output = Output(status: outcome.status, timedOut: outcome.timedOut, stdout: data, logTail: outcome.logTail)
        if output.ok || (probe && !output.timedOut) { try? FileManager.default.removeItem(atPath: log) }
        return output
    }
}
