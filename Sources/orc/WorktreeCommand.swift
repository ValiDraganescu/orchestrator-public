import Foundation
import OrchestratorShared

/// `orc worktree` — provision a fresh git worktree for the project through
/// the running app (`create_worktree`: `git worktree add` on a new
/// `worktree/<slug>-<short>` branch, `.mcp.json` / hooks / skills seeded
/// against the PARENT project's socket, project-local `.claude/` mirrored)
/// and print the result as JSON.
///
/// Like `adopt`, it runs from terminals Orchestrator did not spawn — the
/// IDEA plugin calls it, then opens a terminal tab inside the printed
/// `worktree_path` running `orc adopt --forked-from <base>`. So it resolves
/// the socket the same way and branches before main.swift's socket guard.
///
/// Base branch: `--base` when given, else the branch currently checked out
/// in the project's main checkout (what the user is looking at), else the
/// project's configured default branch.
enum WorktreeCommand {
    static func run(_ rest: [String]) -> Never {
        var base: String?
        var hint: String?
        var cwdArg: String?
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--base":
                i += 1
                guard i < rest.count else { die("--base requires a value") }
                base = rest[i]
            case "--hint":
                i += 1
                guard i < rest.count else { die("--hint requires a value") }
                hint = rest[i]
            case "--cwd":
                i += 1
                guard i < rest.count else { die("--cwd requires a value") }
                cwdArg = rest[i]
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
        let socketPath = Adopt.requireSocketPath(forCwd: cwd)

        let client: Client
        do {
            client = try Client(socketPath: socketPath)
        } catch {
            die("cannot connect to Orchestrator at \(socketPath): \(error) — is the app running?")
        }
        var args: [String: AnyCodable] = [:]
        if let base, !base.isEmpty {
            args["base"] = AnyCodable(base)
        } else {
            args["base_from_current_branch"] = AnyCodable(true)
        }
        if let hint, !hint.isEmpty { args["hint"] = AnyCodable(hint) }

        let response: Response
        do {
            response = try client.request(Request(cmd: "create_worktree", args: args))
        } catch {
            die("create_worktree request failed: \(error)")
        }
        guard response.ok else { die(response.error ?? "create_worktree rejected") }
        guard let result = response.result?.value as? [String: Any] else {
            die("malformed create_worktree response")
        }
        // create_worktree reports failures as a discriminated result, not
        // `ok: false` — surface them as a CLI failure with the message.
        if let code = result["error"] as? String {
            die("\(code): \(result["message"] as? String ?? "worktree creation failed")")
        }
        printJSON(result)
        exit(0)
    }
}
