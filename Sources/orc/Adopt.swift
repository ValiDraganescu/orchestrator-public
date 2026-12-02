import Darwin
import Foundation
import OrchestratorShared

/// `orc adopt` — join the Orchestrator team from a terminal Orchestrator did
/// NOT spawn (an IntelliJ/VS Code terminal tab, a plain Terminal.app window).
///
/// Flow:
///   1. Resolve the project's control socket: `$ORCHESTRATOR_SOCKET` when the
///      shell is already Orchestrator-managed, otherwise map the target cwd
///      to a project root via `state.json` and derive
///      `sockets/<first-8-hex>.sock` (same rule as `ProjectSocketPath.path`).
///   2. `adopt_external_session` with our own pid — the app mints a session
///      UUID, adds an external Team row, and returns the exact `claude …`
///      launch command an in-app spawn would have typed into the PTY.
///   3. Export the Orchestrator env contract (`ORCHESTRATOR_SOCKET`,
///      `ORCHESTRATOR_SESSION_ID`, `ORCHESTRATOR_BIN`, PATH prepend) and
///      `exec` the launch command through the user's login shell. `exec` at
///      every hop keeps the pid we reported alive as Claude's own pid, so
///      the app can SIGTERM it on close_terminal, and the reaper can watch
///      it for death.
enum Adopt {
    static func run(_ rest: [String]) -> Never {
        var agent: String?
        var model: String?
        var name: String?
        var cwdArg: String?
        // Cosmetic "from <base>" chip on the Team row when cwd is a worktree
        // (`orc worktree` echoes the base it forked from).
        var forkedFrom: String?
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--agent":
                i += 1
                guard i < rest.count else { die("--agent requires a value") }
                agent = rest[i]
            case "--model":
                i += 1
                guard i < rest.count else { die("--model requires a value") }
                model = rest[i]
            case "--name":
                i += 1
                guard i < rest.count else { die("--name requires a value") }
                name = rest[i]
            case "--cwd":
                i += 1
                guard i < rest.count else { die("--cwd requires a value") }
                cwdArg = rest[i]
            case "--forked-from":
                i += 1
                guard i < rest.count else { die("--forked-from requires a value") }
                forkedFrom = rest[i]
            default:
                die("unknown arg: \(rest[i])")
            }
            i += 1
        }

        let fm = FileManager.default
        let cwd: String = {
            guard let cwdArg else { return fm.currentDirectoryPath }
            let url = cwdArg.hasPrefix("/")
                ? URL(fileURLWithPath: cwdArg)
                : URL(fileURLWithPath: cwdArg, relativeTo: URL(fileURLWithPath: fm.currentDirectoryPath))
            return url.standardizedFileURL.path
        }()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
            die("cwd does not exist or is not a directory: \(cwd)")
        }

        let socketPath = requireSocketPath(forCwd: cwd)

        var client: Client?
        do {
            client = try Client(socketPath: socketPath)
        } catch {
            die("cannot connect to Orchestrator at \(socketPath): \(error) — is the app running?")
        }

        var args: [String: AnyCodable] = [
            "pid": AnyCodable(Int(getpid())),
            "cwd": AnyCodable(cwd),
        ]
        if let agent, !agent.isEmpty { args["agent"] = AnyCodable(agent) }
        if let model, !model.isEmpty { args["model"] = AnyCodable(model) }
        if let name, !name.isEmpty { args["name"] = AnyCodable(name) }
        if let forkedFrom, !forkedFrom.isEmpty { args["worktree_forked_from"] = AnyCodable(forkedFrom) }

        let response: Response
        do {
            response = try client!.request(Request(cmd: "adopt_external_session", args: args))
        } catch {
            die("adopt request failed: \(error)")
        }
        guard response.ok else { die(response.error ?? "adopt rejected") }
        guard let result = response.result?.value as? [String: Any],
              let sessionID = result["id"] as? String,
              let launch = result["launch_command"] as? String else {
            die("malformed adopt response")
        }

        // Drop the control connection before exec — Claude's own `orc mcp`
        // subprocess opens its own connection; leaking this fd into the
        // exec'd process would hold a phantom connection open in the app
        // for the worker's whole life.
        client = nil

        setenv("ORCHESTRATOR_SOCKET", socketPath, 1)
        setenv("ORCHESTRATOR_SESSION_ID", sessionID, 1)
        let selfPath = resolveOwnBinaryPath()
        setenv("ORCHESTRATOR_BIN", selfPath, 1)
        let selfDir = (selfPath as NSString).deletingLastPathComponent
        let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let mergedPath = existingPath.split(separator: ":").map(String.init).contains(selfDir)
            ? existingPath
            : (existingPath.isEmpty ? selfDir : "\(selfDir):\(existingPath)")
        setenv("PATH", mergedPath, 1)

        if chdir(cwd) != 0 {
            die("chdir \(cwd): \(String(cString: strerror(errno)))")
        }

        // Login shell (-l) so rc files build the real PATH (nvm etc.) before
        // the launch command resolves `claude`; `exec` keeps our pid.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let shellCmd = "exec \(launch)"
        let argv: [UnsafeMutablePointer<CChar>?] = [
            strdup(shell), strdup("-l"), strdup("-c"), strdup(shellCmd), nil,
        ]
        execv(shell, argv)
        die("exec \(shell) failed: \(String(cString: strerror(errno)))")
    }

    /// `$ORCHESTRATOR_SOCKET` when set, else the project socket that owns
    /// `cwd` (see `resolveSocketPath`); dies with the shared "is the app
    /// running?" hint otherwise. Used by every subcommand that runs from a
    /// terminal Orchestrator did not spawn (`adopt`, `worktree`).
    static func requireSocketPath(forCwd cwd: String) -> String {
        if let env = OrcEnv.socketPath { return env }
        if let resolved = resolveSocketPath(forCwd: cwd) { return resolved }
        die("""
        cannot find an Orchestrator project for \(cwd)
        (no ORCHESTRATOR_SOCKET in env, and no root in state.json owns this path —
        is the Orchestrator app running with this folder added as a project?)
        """)
    }

    /// Map a working directory to its project's per-project socket by
    /// scanning `state.json` for the root whose `cwd` is the deepest
    /// ancestor of (or equal to) `cwd`. A linked git worktree lives in a
    /// sibling `<project>-worktrees/` folder no root owns, so when nothing
    /// matches, retry with the worktree's main checkout (the parent of its
    /// common git dir) — that is what lets `orc adopt` run inside a worktree
    /// the IDEA plugin (or anyone) created. Mirrors `ProjectSocketPath.path`:
    /// `<app support>/<namespace>/sockets/<first-8-hex-of-UUID>.sock`.
    static func resolveSocketPath(forCwd cwd: String) -> String? {
        if let direct = socketPath(ownerOf: cwd) { return direct }
        guard let main = mainCheckout(ofWorktree: cwd), main != cwd else { return nil }
        return socketPath(ownerOf: main)
    }

    /// Main checkout of the linked worktree containing `cwd`, or nil when
    /// `cwd` is not inside a linked worktree (or git is unavailable).
    private static func mainCheckout(ofWorktree cwd: String) -> String? {
        guard let gitDir = git(["rev-parse", "--path-format=absolute", "--absolute-git-dir"], cwd: cwd),
              let commonDir = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd: cwd) else { return nil }
        let g = URL(fileURLWithPath: gitDir).standardizedFileURL.path
        let c = URL(fileURLWithPath: commonDir).standardizedFileURL.path
        guard g != c, (c as NSString).lastPathComponent == ".git" else { return nil }
        return (c as NSString).deletingLastPathComponent
    }

    /// Trimmed stdout of a successful `git` run, nil on any failure.
    static func git(_ args: [String], cwd: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Drain before waiting — a full pipe buffer would block git forever.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func socketPath(ownerOf cwd: String) -> String? {
        let fm = FileManager.default
        guard let appSupport = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        let base = appSupport.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
        let stateURL = base.appendingPathComponent("state.json")
        guard let data = try? Data(contentsOf: stateURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = obj["roots"] as? [[String: Any]] else { return nil }

        var best: (cwd: String, id: String)?
        for root in roots {
            guard let rootCwd = root["cwd"] as? String, let id = root["id"] as? String else { continue }
            let normalized = rootCwd.hasSuffix("/") && rootCwd.count > 1 ? String(rootCwd.dropLast()) : rootCwd
            guard cwd == normalized || cwd.hasPrefix(normalized + "/") else { continue }
            if best == nil || normalized.count > best!.cwd.count {
                best = (normalized, id)
            }
        }
        guard let match = best, let uuid = UUID(uuidString: match.id) else { return nil }
        let short = uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8)
        return base
            .appendingPathComponent("sockets", isDirectory: true)
            .appendingPathComponent("\(short).sock")
            .path
    }

    /// Absolute path to this `orc` binary — same resolution order as
    /// `ProjectInitializer`: `$ORCHESTRATOR_BIN` when already set (we're a
    /// re-exec inside a managed shell), else argv[0] standardized.
    private static func resolveOwnBinaryPath() -> String {
        if let bin = ProcessInfo.processInfo.environment["ORCHESTRATOR_BIN"], !bin.isEmpty {
            return bin
        }
        let argv0 = CommandLine.arguments[0]
        if argv0.hasPrefix("/") {
            return URL(fileURLWithPath: argv0).standardizedFileURL.path
        }
        return URL(fileURLWithPath: argv0, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            .standardizedFileURL.path
    }
}
