import Foundation
import OrchestratorCore

/// The programs language servers run on: the user's login-shell PATH (nix,
/// nvm, cargo, go), the newest Node under nvm (servers want a recent one,
/// whatever a project's `.nvmrc` says), and pnpm (npm as the fallback) to
/// install them. Resolved once, off the main actor.
struct Toolchain: Sendable {
    var path: String
    var node: String?
    var pnpm: String?
    var npm: String?

    /// The environment every server and install runs with: the app's own,
    /// minus what only Orchestrator's terminals should carry, with the
    /// node's folder first on PATH (npm bins are `#!/usr/bin/env node`).
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("ORCHESTRATOR_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env.removeValue(forKey: key)
        }
        var parts = path.split(separator: ":").map(String.init)
        if let node {
            let dir = (node as NSString).deletingLastPathComponent
            parts.removeAll { $0 == dir }
            parts.insert(dir, at: 0)
        }
        env["PATH"] = parts.joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }

    /// The first executable called `name` on PATH, or in `extra` folders.
    func which(_ name: String, extra: [String] = []) -> String? {
        let fm = FileManager.default
        for dir in path.split(separator: ":").map(String.init) + extra {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: Toolchain?

    /// Spawns the login shell the first time: never call on the main actor.
    static func current() -> Toolchain {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let home = NSHomeDirectory()
        var path = Shell.loginShellPATH() ?? ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        for extra in ["\(home)/.nix-profile/bin", "/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin",
                      "\(home)/.cargo/bin", "\(home)/go/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        where !path.split(separator: ":").contains(Substring(extra)) {
            path += ":" + extra
        }
        var chain = Toolchain(path: path)
        chain.node = newestNVMNode(home: home) ?? chain.which("node")
        let nodeDir = chain.node.map { ($0 as NSString).deletingLastPathComponent }
        chain.pnpm = chain.which("pnpm", extra: nodeDir.map { [$0] } ?? [])
        chain.npm = nodeDir.map { ($0 as NSString).appendingPathComponent("npm") }.flatMap {
            FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil
        } ?? chain.which("npm")
        cached = chain
        return chain
    }

    /// The highest `~/.nvm/versions/node/v*` with a node binary.
    private static func newestNVMNode(home: String) -> String? {
        let dir = "\(home)/.nvm/versions/node"
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        func parts(_ v: String) -> [Int] { v.dropFirst().split(separator: ".").map { Int($0) ?? 0 } }
        let sorted = versions.filter { $0.hasPrefix("v") }.sorted { parts($0).lexicographicallyPrecedes(parts($1)) }
        for version in sorted.reversed() {
            let node = "\(dir)/\(version)/bin/node"
            if FileManager.default.isExecutableFile(atPath: node) { return node }
        }
        return nil
    }
}
