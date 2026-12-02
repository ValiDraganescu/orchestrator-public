import Foundation
import OrchestratorCore
import OrchestratorShared

/// Where code intelligence keeps its files: `<App Support>/<namespace>/code-intel/`
/// (the Lab and the test bundle get their own).
enum CodeIntelPaths {
    static var root: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent(AppSupportNamespace.name).appendingPathComponent("code-intel").path
    }
    static var servers: String { root + "/servers" }
    static var indexes: String { root + "/indexes" }
    static var logs: String { root + "/logs" }

    /// A stable, readable file name for a worktree: its folder name and an
    /// FNV-1a hash of its path.
    static func key(for worktree: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in worktree.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let folder = (worktree as NSString).lastPathComponent.replacingOccurrences(of: " ", with: "_")
        return "\(folder)-\(String(hash, radix: 36))"
    }
}

/// Installs npm language servers, once per exact package set, into their
/// own folder under `code-intel/servers/`, with pnpm (`--ignore-scripts`:
/// nothing a package ships runs at install time), npm when there is no
/// pnpm. Shared by every worktree: two asking for the same set wait on one
/// install.
actor ServerInstaller {
    static let shared = ServerInstaller()

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private var inFlight: [String: Task<String, Error>] = [:]

    nonisolated static func folder(for packages: [String]) -> String {
        let name = packages.joined(separator: "+").replacingOccurrences(of: "/", with: "_")
        return CodeIntelPaths.servers + "/" + name
    }

    /// The installed `.bin/<bin>` path when present (no install).
    nonisolated static func installedBinary(packages: [String], bin: String) -> String? {
        let dir = folder(for: packages)
        let binary = dir + "/node_modules/.bin/" + bin
        guard FileManager.default.fileExists(atPath: dir + "/installed.json"),
              FileManager.default.isExecutableFile(atPath: binary) else { return nil }
        return binary
    }

    /// Installs (or finds) the set and returns its folder.
    func install(packages: [String], toolchain: Toolchain) async throws -> String {
        let key = packages.joined(separator: "+")
        if let task = inFlight[key] { return try await task.value }
        let task = Task<String, Error> {
            let dir = Self.folder(for: packages)
            if FileManager.default.fileExists(atPath: dir + "/installed.json") { return dir }
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let manifest = dir + "/package.json"
            if !FileManager.default.fileExists(atPath: manifest) {
                try Data(#"{"name":"orchestrator-language-server","private":true}"#.utf8).write(to: URL(fileURLWithPath: manifest))
            }
            let log = CodeIntelPaths.logs + "/install-" + (dir as NSString).lastPathComponent + ".log"
            let executable: String
            let arguments: [String]
            if let pnpm = toolchain.pnpm {
                executable = pnpm
                arguments = ["add", "--save-exact", "--ignore-scripts", "--config.confirmModulesPurge=false"] + packages
            } else if let npm = toolchain.npm {
                executable = npm
                arguments = ["install", "--save-exact", "--ignore-scripts", "--no-audit", "--no-fund"] + packages
            } else {
                throw Failure(description: "Neither pnpm nor npm was found on your login shell's PATH")
            }
            let outcome = try await LoggedProcess.run(executable, arguments, environment: toolchain.environment,
                                                      cwd: dir, log: log, timeout: 600)
            guard outcome.status == 0, !outcome.timedOut else {
                throw Failure(description: outcome.timedOut ? "The install took over 10 minutes" : (outcome.logTail.split(separator: "\n").last.map(String.init) ?? "install failed"))
            }
            let stamp = #"{"packages":[\#(packages.map { "\"\($0)\"" }.joined(separator: ","))],"installed":"\#(ISO8601DateFormatter().string(from: Date()))"}"#
            try Data(stamp.utf8).write(to: URL(fileURLWithPath: dir + "/installed.json"))
            return dir
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }
}
