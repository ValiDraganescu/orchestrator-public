import Foundation
import XCTest
@testable import OrchestratorProjectDocs

/// A real git repository in a temp folder, removed with the test.
final class GitFixture {
    let root: URL
    /// The main checkout.
    let repo: URL
    let checkout: DocsCheckout

    var docs: URL { repo.appendingPathComponent("project-docs", isDirectory: true) }
    /// Where the docs were before the migration.
    var legacy: URL { repo.appendingPathComponent("docs", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-docs-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        repo = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        checkout = DocsCheckout(git: DocsGit(logDirectory: root.appendingPathComponent("logs").path))
        try git("init", "-q", "-b", "main")
        try configure(repo)
        try write("src/main.txt", "code\n")
        try commit("initial commit")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func configure(_ checkout: URL) throws {
        try git("config", "user.email", "tests@example.com", in: checkout)
        try git("config", "user.name", "Tests", in: checkout)
        try git("config", "commit.gpgsign", "false", in: checkout)
    }

    /// Runs git, failing the test on a non-zero exit. Returns trimmed stdout.
    @discardableResult
    func git(_ args: String..., in directory: URL? = nil) throws -> String {
        let result = run(args, in: directory ?? repo)
        if result.status != 0 {
            throw NSError(domain: "GitFixture", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(result.output)",
            ])
        }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs git and reports the exit status instead of throwing.
    func run(_ args: [String], in directory: URL) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: DocsGit.locateGit() ?? "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { environment[key] = nil }
        environment["LC_ALL"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func write(_ path: String, _ text: String, in directory: URL? = nil) throws {
        let file = (directory ?? repo).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func read(_ path: String, in directory: URL? = nil) -> String? {
        try? String(contentsOf: (directory ?? repo).appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String, in directory: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (directory ?? repo).appendingPathComponent(path).path)
    }

    func commit(_ message: String, in directory: URL? = nil) throws {
        try git("add", "-A", in: directory)
        try git("commit", "-q", "-m", message, in: directory)
    }

    /// The default branch tracks `docs/` the old way: three commits, the
    /// feature file touched by two of them, plus untracked files beside them.
    func makeLegacyDocs() throws {
        try write("docs/features/x/feature.md", "# X\n\nv1\n")
        try commit("docs: start feature x")
        try write("docs/features/x/feature.md", "# X\n\nv2\n")
        try write("src/main.txt", "code v2\n")
        try commit("feat: x, with its docs")
        try write("docs/knowledge/topic.md", "# Topic\n")
        try write("docs/issues/tasks.md", "| ID | Title |\n")
        try write("docs/project.md", "# Project\n")
        try write("docs/app/page.css", "body {}\n")
        try commit("docs: knowledge, issues, profile")
        try write("docs/features/x/shots/a.png", "not really a png\n")
        try write("docs/scratch.txt", "untracked note\n")
    }

    /// Stages and commits everything but the untracked files `makeLegacyDocs` left under `docs/`.
    func commitCode(_ message: String) throws {
        try git("add", "-A", "--", ".", ":(exclude)docs/scratch.txt", ":(exclude)docs/features/x/shots")
        try git("commit", "-q", "-m", message)
    }

    /// Every file under `directory` with its bytes (git's own files left out).
    func files(in directory: URL) -> [String: Data] {
        var found: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == ".git" { enumerator?.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            found[String(url.path.dropFirst(directory.path.count))] = FileManager.default.contents(atPath: url.path) ?? Data()
        }
        return found
    }

    /// Everything a refused or failed operation must leave alone: refs, HEAD,
    /// the index, worktrees, the exclude file and every file's content.
    func snapshot() throws -> String {
        var parts = [
            "HEAD: " + (try git("rev-parse", "HEAD")),
            "branch: " + (try git("rev-parse", "--abbrev-ref", "HEAD")),
            "refs:\n" + (try git("for-each-ref", "--format=%(refname) %(objectname)")),
            "status:\n" + (try git("status", "--porcelain", "--untracked-files=all")),
            "worktrees:\n" + (try git("worktree", "list", "--porcelain")),
            "exclude:\n" + (read(".git/info/exclude") ?? "<none>"),
        ]
        let enumerator = FileManager.default.enumerator(at: repo, includingPropertiesForKeys: [.isRegularFileKey])
        var files: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == ".git" { enumerator?.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "<binary>"
            files.append("\(url.path.dropFirst(repo.path.count)) = \(text)")
        }
        parts.append("files:\n" + files.sorted().joined(separator: "\n"))
        return parts.joined(separator: "\n\n")
    }
}
