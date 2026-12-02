import Foundation
import OrchestratorShared

/// `ask_grok`: web research by xAI's Grok through the Grok Build CLI
/// (`grok -p`, headless). Grok searches the open web AND X (x.com) — its
/// `x_search` tools reach posts no other agent can — and answers with every
/// claim cited, X posts as `x.com/<user>/status/<id>` links.
///
/// Grok gets the research tools only (`web_search`, `web_fetch`,
/// `x_search`; every local tool is disallowed), runs in an empty folder of
/// its own (no project config, MCP servers or hooks load there) with the
/// `ORCHESTRATOR_*` variables scrubbed, and the question goes in through a
/// file with `--verbatim`, so it is never read as a flag, slash command or
/// `@file` mention. Each run keeps its question, NDJSON stream and log
/// under `<App Support>/<AppName>/ask-grok/runs/` (newest `keptRuns`).
public enum AskGrok {
    public static let efforts = ["low", "medium", "high", "xhigh"]
    public static let defaultEffort = "medium"
    static let timeout: TimeInterval = 15 * 60
    static let keptRuns = 50
    static let maxQuestionChars = 50_000

    static let tools = "web_search,web_fetch,x_search"
    static let disallowedTools = [
        "read_file", "list_dir", "grep", "run_terminal_command", "search_replace",
        "spawn_subagent", "memory_search", "todo_write",
    ].joined(separator: ",")

    /// Appended to Grok's system prompt (`--rules`).
    static let rules = """
    You are the web research service for an AI coding agent. The agent sent you one question; your answer goes back to it verbatim.
    - Research, don't recall: search the open web (web_search, web_fetch) AND X (x_search) for every question. X is where releases, maintainer comments, outages and reactions show up first.
    - Prefer primary sources: official docs, changelogs, release notes, repositories, maintainers' own posts.
    - Cite every claim inline with its source URL. For X, link the specific post: https://x.com/<user>/status/<id>.
    - Give absolute dates for anything time-sensitive. Say when sources disagree, and say what you could not verify.
    - Lead with the direct answer. Include exact versions, flags, API names and short code when they matter.
    - You cannot see the agent's files or repository and must not ask for them. If the question is ambiguous, answer the most likely reading and state the assumption.
    - End with a "Sources" list of every URL you used.
    """

    public struct Request: Equatable {
        public var question: String
        /// A previous answer's `grok_session_id`: continue that conversation.
        public var sessionID: String?
        public var effort: String
        public var model: String?

        public init(args: [String: AnyCodable]?) throws {
            let question = (args?["question"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { throw CommandError("question required") }
            guard question.count <= AskGrok.maxQuestionChars else {
                throw CommandError("question is \(question.count) characters; the limit is \(AskGrok.maxQuestionChars)")
            }
            self.question = question

            if let raw = args?["session_id"]?.string?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
                guard UUID(uuidString: raw) != nil else {
                    throw CommandError("session_id must be the grok_session_id of an earlier answer (a UUID)")
                }
                sessionID = raw.lowercased()
            }

            let effort = (args?["effort"]?.string ?? AskGrok.defaultEffort).lowercased()
            guard AskGrok.efforts.contains(effort) else {
                throw CommandError("effort must be one of \(AskGrok.efforts.joined(separator: ", "))")
            }
            self.effort = effort

            if let model = args?["model"]?.string?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
                guard model.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
                    throw CommandError("model must be a Grok model id such as grok-4.7 (see `grok models`)")
                }
                self.model = model
            }
        }
    }

    static func arguments(_ request: Request, promptFile: String) -> [String] {
        var args = [
            "--prompt-file", promptFile,
            "--verbatim",
            "--output-format", "streaming-messages-json",
            "--tools", tools,
            "--disallowed-tools", disallowedTools,
            "--always-approve",
            "--no-subagents",
            "--no-plan",
            "--no-auto-update",
            "--effort", request.effort,
            "--rules", rules,
        ]
        if let model = request.model { args += ["--model", model] }
        if let session = request.sessionID { args += ["--resume", session] }
        return args
    }

    /// The app's environment without the `ORCHESTRATOR_*` variables (Grok
    /// must not reach the control socket), with the binary's folder and the
    /// system folders on PATH.
    static func environment(_ base: [String: String], binary: String) -> [String: String] {
        var env = base.filter { !$0.key.hasPrefix("ORCHESTRATOR_") }
        let dirs = [(binary as NSString).deletingLastPathComponent, "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (dirs + existing.filter { !dirs.contains($0) }).joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }

    public static func defaultRoot() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true)) ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("ask-grok", isDirectory: true)
            .path
    }

    public static func execute(_ args: [String: AnyCodable]?, root: String = defaultRoot(),
                               binary: String? = nil) async throws -> AnyCodable {
        let request = try Request(args: args)
        guard let grok = binary ?? GrokBinary.resolve() else {
            throw CommandError("Grok CLI not found. Install Grok Build (https://x.ai/cli), then run `grok login` once.")
        }

        let fm = FileManager.default
        let workspace = (root as NSString).appendingPathComponent("workspace")
        let runDir = (root as NSString).appendingPathComponent("runs/\(runStamp())")
        try fm.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: runDir, withIntermediateDirectories: true)
        let promptFile = (runDir as NSString).appendingPathComponent("question.md")
        let stream = (runDir as NSString).appendingPathComponent("stream.ndjson")
        let log = (runDir as NSString).appendingPathComponent("grok.log")
        try request.question.write(toFile: promptFile, atomically: true, encoding: .utf8)

        let outcome: LoggedProcess.Outcome
        do {
            outcome = try await LoggedProcess.run(
                grok, arguments(request, promptFile: promptFile),
                environment: environment(ProcessInfo.processInfo.environment, binary: grok),
                cwd: workspace, log: log, stdout: stream, timeout: timeout)
        } catch let e as LoggedProcess.LaunchError {
            throw CommandError(e.message)
        }
        prune(runs: (root as NSString).appendingPathComponent("runs"))

        let ndjson = (try? String(contentsOfFile: stream, encoding: .utf8)) ?? ""
        guard let answer = AskGrokAnswer.parse(ndjson: ndjson) else {
            if outcome.timedOut {
                throw CommandError("Grok gave no answer within \(Int(timeout / 60)) minutes (run folder: \(runDir)).")
            }
            let reason = errorMessage(ndjson: ndjson) ?? outcome.logTail
            throw CommandError("grok exited \(outcome.status) without an answer: \(reason) (run folder: \(runDir))")
        }
        guard !answer.isError else {
            throw CommandError("Grok failed: \(answer.text) (run folder: \(runDir))")
        }

        Log.info("ask_grok: effort=\(request.effort) web=\(answer.webSearches) fetch=\(answer.webFetches) x=\(answer.xSearches) "
                 + "cost=\(answer.costUSD ?? 0) ms=\(answer.durationMS ?? 0) session=\(answer.sessionID ?? "-")")

        var result: [String: Any] = [
            "answer": answer.text,
            "effort": request.effort,
            "web_searches": answer.webSearches,
            "web_fetches": answer.webFetches,
            "x_searches": answer.xSearches,
            "x_posts_cited": answer.xPostLinks,
            "trail": answer.trail,
            "run_dir": runDir,
        ]
        if let id = answer.sessionID { result["grok_session_id"] = id }
        if let model = request.model { result["model"] = model }
        if let cost = answer.costUSD { result["cost_usd"] = cost }
        if let ms = answer.durationMS { result["duration_seconds"] = Double(ms) / 1000 }
        return AnyCodable(result)
    }

    /// `{"type":"error","message":…}` — what grok prints to stdout when it
    /// refuses to start (unknown model, not signed in).
    static func errorMessage(ndjson: String) -> String? {
        for line in ndjson.split(whereSeparator: \.isNewline) {
            if let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               event["type"] as? String == "error", let message = event["message"] as? String {
                return message
            }
        }
        return nil
    }

    /// `yyyyMMdd-HHmmss-<8hex>` — run folder names that sort by time.
    static func runStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(f.string(from: Date()))-\(UUID().uuidString.prefix(8).lowercased())"
    }

    /// Keeps the newest `keep` run folders (their names sort by time).
    static func prune(runs: String, keep: Int = keptRuns) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: runs) else { return }
        for name in names.sorted().dropLast(keep) {
            try? fm.removeItem(atPath: (runs as NSString).appendingPathComponent(name))
        }
    }
}
