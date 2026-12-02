import Foundation
import OrchestratorCore

/// Why a Project tree could not be read, worded for the operator.
public enum ProjectTreeError: Error, Equatable, Sendable, LocalizedError {
    /// `node` is not installed (or not where the app looks).
    case nodeMissing
    /// The profile names a module that is not there (relative to the main checkout).
    case moduleMissing(String)
    /// The module threw, or did not return entries: its own message, then the stack.
    case moduleFailed(message: String, detail: String)
    /// The module ran but what it returned is not a tree.
    case badOutput(String)
    case timedOut(seconds: Int)
    /// `node` could not be started.
    case launchFailed(String)

    public var title: String {
        switch self {
        case .nodeMissing: return "Node.js was not found"
        case .moduleMissing: return "The tree module is not there"
        case .moduleFailed: return "The tree module failed"
        case .badOutput: return "The tree module did not return a tree"
        case .timedOut: return "The tree module took too long"
        case .launchFailed: return "Node.js could not be started"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .nodeMissing:
            return "The Project tree's module is a Node ES module, and no `node` was found on the login shell's PATH, in ~/.nvm or in the usual folders. Install Node.js (for example `nix profile install nixpkgs#nodejs`), then reload."
        case .moduleMissing(let path):
            return "project.md names `tree: \(path)`, but there is no such file in the main checkout."
        case .moduleFailed(let message, _):
            return message
        case .badOutput(let why):
            return why
        case .timedOut(let seconds):
            return "The module did not finish within \(seconds) second\(seconds == 1 ? "" : "s") and was stopped."
        case .launchFailed(let why):
            return why
        }
    }

    /// More to show under the message (a stack trace); empty for none.
    public var detail: String {
        if case .moduleFailed(_, let detail) = self { return detail }
        return ""
    }
}

/// Reads a project's Project tree: runs `node` on the bundled runner, which imports the
/// profile's `tree` module and writes what it returns as JSON, then tags each page with the
/// features whose docs mention it.
///
/// Everything here runs off the main actor: the process goes through `LoggedProcess`
/// (`terminationHandler`, a log file, a timeout), with the main checkout as its cwd.
public struct ProjectTreeLoader: Sendable {
    public static let defaultTimeout: TimeInterval = 20

    public var timeout: TimeInterval
    /// Where the runs' logs and answers go.
    public var logDirectory: String
    /// The `node` binary; nil when there is none.
    public var node: @Sendable () -> String?

    public init(timeout: TimeInterval = ProjectTreeLoader.defaultTimeout, logDirectory: String? = nil,
                node: @escaping @Sendable () -> String? = { NodeLocator.locate() }) {
        self.timeout = timeout
        self.logDirectory = logDirectory ?? DocsGit.defaultLogDirectory()
        self.node = node
    }

    /// The bundled runner (`Resources/tree/project-tree-runner.mjs`).
    public static var runner: URL? {
        Bundle.docsResources.url(forResource: "project-tree-runner", withExtension: "mjs", subdirectory: "Resources/tree")
            ?? Bundle.docsResources.url(forResource: "project-tree-runner", withExtension: "mjs", subdirectory: "tree")
    }

    /// The project's tree with its features; nil when the profile names no `tree` module.
    public func load(mainCheckout: URL, docs: URL) async throws -> ProjectTree? {
        let profile = DocsProfile.load(docs: docs)
        guard let relative = profile.tree, let module = profile.treeURL(mainCheckout: mainCheckout) else { return nil }
        let tree = try await read(module: module, named: relative, mainCheckout: mainCheckout)
        return tree.tagged(ProjectTreeMentions.load(docs: docs))
    }

    /// The module's pages by entry point, without features.
    public func read(module: URL, named relative: String, mainCheckout: URL) async throws -> ProjectTree {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: module.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ProjectTreeError.moduleMissing(relative)
        }
        guard let node = node() else { throw ProjectTreeError.nodeMissing }
        guard let runner = Self.runner else {
            throw ProjectTreeError.launchFailed("The app's tree runner is missing from its bundle.")
        }
        let name = "tree-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
        let log = (logDirectory as NSString).appendingPathComponent("\(name).log")
        let answer = (logDirectory as NSString).appendingPathComponent("\(name).json")
        defer { try? FileManager.default.removeItem(atPath: answer) }

        var environment = ProcessInfo.processInfo.environment
        // The module may start tools of its own: they find the same node, and what a login shell has.
        let ownDirectory = (node as NSString).deletingLastPathComponent
        environment["PATH"] = ([ownDirectory] + (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
            .filter { $0 != ownDirectory }).joined(separator: ":")
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = nil

        let outcome: LoggedProcess.Outcome
        do {
            outcome = try await LoggedProcess.run(node, [runner.path, module.path, mainCheckout.path, answer],
                                                  environment: environment, cwd: mainCheckout.path, log: log, timeout: timeout)
        } catch {
            throw ProjectTreeError.launchFailed("\(error)")
        }
        if outcome.timedOut { throw ProjectTreeError.timedOut(seconds: Int(timeout.rounded())) }

        let printed = outcome.logTail.split(separator: "\n").filter { !$0.hasPrefix("$ ") }.joined(separator: "\n")
        guard let data = FileManager.default.contents(atPath: answer), !data.isEmpty else {
            // The runner never wrote: node itself refused (too old for the module, killed, …).
            throw ProjectTreeError.moduleFailed(
                message: "node exited with status \(outcome.status) before the module returned.", detail: printed)
        }
        // A run that worked leaves nothing behind; a failure's log stays for the operator.
        let result: RunnerAnswer
        do {
            result = try JSONDecoder().decode(RunnerAnswer.self, from: data)
        } catch {
            throw ProjectTreeError.badOutput("What the module returned is not a tree of entries: \(Self.reason(error)). Each entry is `tree(name, host, [{ path, file }…])`.")
        }
        guard result.ok, let nodes = result.entries else {
            throw ProjectTreeError.moduleFailed(message: result.error ?? "The module failed without a message.",
                                                detail: Self.stack(result.stack, after: result.error))
        }
        try? FileManager.default.removeItem(atPath: log)
        return ProjectTree.make(module: relative, nodes: nodes)
    }

    private struct RunnerAnswer: Decodable {
        var ok: Bool
        var entries: [ProjectTreeNode]?
        var error: String?
        var stack: String?
    }

    /// The stack's frames in the module: without its first line when that only repeats the message.
    private static func stack(_ stack: String?, after message: String?) -> String {
        guard let stack, !stack.isEmpty else { return "" }
        var lines = stack.components(separatedBy: "\n")
        if let message, let first = lines.first, message.hasPrefix(first) || first.hasPrefix(message) { lines.removeFirst() }
        // The runner's own frames and node's internals say nothing about the module.
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("project-tree-runner.mjs") && !$0.contains("node:internal") }
            .prefix(12).joined(separator: "\n")
    }

    private static func reason(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        case .keyNotFound(let key, _):
            return "missing \(key.stringValue)"
        @unknown default:
            return "\(decoding)"
        }
    }
}
