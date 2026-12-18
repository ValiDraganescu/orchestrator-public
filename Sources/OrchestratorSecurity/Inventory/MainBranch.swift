import Foundation

/// The git side of "the report is the main branch's": which branch is
/// main, fetching it, the commit it points at, and the inventory at a
/// commit. Every call goes through `ToolRunner` (off main, logged); nothing
/// here touches a working tree, so the main checkout can be on any branch.
public enum MainBranch {
    /// Resolves the project's main branch in `repo` (any path inside the
    /// repository): `pinned` (the project's default branch) else the
    /// remote's HEAD else `main` / `master`; its remote (the branch's
    /// upstream, else `origin`, else the only remote); with `fetch`, a
    /// `git fetch` of that one branch first. `sha` is the remote-tracking
    /// ref's commit, else the local branch's (no remote, or the remote has
    /// no such branch); nil when `repo` is not a git repository.
    public static func resolve(projectID: UUID, repo: String, pinned: String?, fetch: Bool, now: Date = Date(),
                               runner: ToolRunner = gitRunner()) async -> MainBranchHead {
        let fallbackBranch = pinned?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "main"
        guard let git = runner.locate("git") else {
            return MainBranchHead(projectID: projectID, branch: fallbackBranch, error: "git is not installed")
        }
        func run(_ args: [String], _ label: String, timeout: TimeInterval = 30) async -> String? {
            guard let out = try? await runner.run(git, ["-C", repo] + args, label: label, timeout: timeout, probe: true), out.ok else { return nil }
            return out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard await run(["rev-parse", "--show-toplevel"], "git-toplevel")?.isEmpty == false else {
            return MainBranchHead(projectID: projectID, branch: fallbackBranch)
        }
        let remotes = (await run(["remote"], "git-remote") ?? "").split(whereSeparator: \.isNewline).map(String.init)

        var branch = pinned?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        if branch == nil, let head = await run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], "git-symref"),
           let slash = head.firstIndex(of: "/") {
            branch = String(head[head.index(after: slash)...])
        }
        if branch == nil {
            candidates: for candidate in ["main", "master"] {
                for ref in ["refs/heads/\(candidate)"] + remotes.map({ "refs/remotes/\($0)/\(candidate)" }) {
                    if await run(["rev-parse", "--verify", "--quiet", ref], "git-rev-parse") != nil {
                        branch = candidate
                        break candidates
                    }
                }
            }
        }
        let name = branch ?? fallbackBranch

        var remote: String?
        if let configured = await run(["config", "--get", "branch.\(name).remote"], "git-config"), configured != ".", remotes.contains(configured) {
            remote = configured
        } else if remotes.contains("origin") {
            remote = "origin"
        } else if remotes.count == 1 {
            remote = remotes[0]
        }

        var head = MainBranchHead(projectID: projectID, branch: name, remote: remote)
        if let r = remote, fetch {
            let out = try? await runner.run(git, ["-C", repo, "fetch", "--no-tags", "--quiet", r, "+refs/heads/\(name):refs/remotes/\(r)/\(name)"],
                                            label: "git-fetch", timeout: 120)
            if let out, out.ok {
                head.fetchedAt = now
            } else {
                let tail = out?.logTail.split(whereSeparator: \.isNewline).map(String.init)
                    .first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? out?.logTail ?? "git fetch did not run"
                head.error = "fetch \(r)/\(name) failed: \(tail.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
        }
        if let r = remote, let sha = await run(["rev-parse", "--verify", "--quiet", "refs/remotes/\(r)/\(name)^{commit}"], "git-rev-parse") {
            head.sha = sha
        } else if let sha = await run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)^{commit}"], "git-rev-parse") {
            // No remote, or the remote has no such branch: the local branch.
            head.remote = nil
            head.sha = sha
        } else if head.error == nil {
            head.error = "branch \(name) not found (set the project's default branch)"
        }
        return head
    }

    /// Where the checkout's HEAD forked from `commit` (`git merge-base`);
    /// nil when either side doesn't resolve.
    public static func mergeBase(checkout: String, commit: String, runner: ToolRunner = gitRunner()) async -> String? {
        guard let git = runner.locate("git"),
              let out = try? await runner.run(git, ["-C", checkout, "merge-base", commit, "HEAD"], label: "git-merge-base", timeout: 30, probe: true),
              out.ok else { return nil }
        let sha = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    /// The current branch of a checkout (nil when detached or not git).
    public static func currentBranch(checkout: String, runner: ToolRunner = gitRunner()) async -> String? {
        guard let git = runner.locate("git"),
              let out = try? await runner.run(git, ["-C", checkout, "rev-parse", "--abbrev-ref", "HEAD"], label: "git-branch", timeout: 30, probe: true),
              out.ok else { return nil }
        let name = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "HEAD" ? nil : name
    }

    /// The lockfile scan of `commit` (the same files, skips and parsers as
    /// a scan of the disk, read with `git show`), plus the commit's
    /// mitigations file. Items are scoped `scope`.
    public static func inventory(repo: String, commit: String, scope: InventoryScope,
                                 runner: ToolRunner = gitRunner()) async throws -> (scan: LockfileScanResult, mitigations: [Mitigation], mitigationsProblem: String?) {
        guard let git = runner.locate("git") else { throw LockfileParseError("git is not installed") }
        guard let top = try? await runner.run(git, ["-C", repo, "rev-parse", "--show-toplevel"], label: "git-toplevel", timeout: 30, probe: true), top.ok else {
            throw LockfileParseError("\(repo) is not a git repository")
        }
        let root = top.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (scan, _) = try await DependencyChanges.scan(runner, git, root, commit, scope)
        var mitigations: [Mitigation] = []
        var problem: String?
        let shown = try? await runner.run(git, ["-C", root, "show", "\(commit):\(MitigationsFile.relativePath)"], label: "git-show", timeout: 30, probe: true)
        if let shown, shown.ok {
            do { mitigations = try MitigationsFile.parse(shown.stdout) } catch { problem = "unreadable: \(error.localizedDescription)" }
        }
        return (scan, mitigations, problem)
    }

    /// A runner for git: English messages (stable matching), never a
    /// credential prompt.
    public static func gitRunner() -> ToolRunner {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        return ToolRunner(environment: env)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
