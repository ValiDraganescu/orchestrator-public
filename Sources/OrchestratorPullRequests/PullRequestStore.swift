import Combine
import Foundation
import OrchestratorCore
import OrchestratorShared

// The one object the UI, the control handlers and the reviewer session
// share. Owned by `OrchestratorApp` (one per app, all projects), injected
// into the view tree as an environment object and into
// `PullRequestControlHandlers.make`.
//
// Persistence: `<App Support>/pull-requests.sqlite` (ADR-0008 — app-global,
// project-id scoped, raw sqlite3 + WAL like the Knowledge base). Reviews are
// keyed by project + PR number + head SHA; findings hang off a review.
//
// Threading: everything that spawns `git` or `gh` runs off the main actor
// (`offMain`); every `@Published` change happens on the main actor.
// `remote(for:)` reads `.git/config` (no subprocess) so the UI may call it
// from a body.
//
// The reviewer's end-of-pass report arrives as a channel `result` message
// addressed to the project's virtual inbox (`PullRequestAddress`), which the
// store registers on the `ControlServer` (`attachControlPlane`) and reads
// from the `Broker` (`drainInbox`, on every broker change). The sender's
// session id maps it to its review. `configure(terminals:)` alone (no
// broker / control) keeps everything working except that report.

@MainActor
public final class PullRequestStore: ObservableObject {
    /// Open pull requests per project, as last refreshed.
    @Published public private(set) var pullRequests: [UUID: [PullRequestSummary]] = [:]
    /// Recently merged pull requests per project (the list's second group).
    @Published public private(set) var mergedPullRequests: [UUID: [PullRequestSummary]] = [:]
    /// Every review record on disk, newest first.
    @Published public private(set) var reviews: [ReviewRecord] = []
    /// Findings by `ReviewRecord.id`.
    @Published public private(set) var findings: [String: [Finding]] = [:]
    /// Projects with a refresh in flight.
    @Published public private(set) var refreshing: Set<UUID> = []
    /// Last refresh error per project (nil = fine).
    @Published public private(set) var refreshErrors: [UUID: String] = [:]
    @Published public private(set) var lastRefreshed: [UUID: Date] = [:]
    /// The user's `gh` login per project (the active account on the
    /// project's GitHub host), filled by `refresh(project:)`.
    @Published public private(set) var logins: [UUID: String] = [:]
    /// Why the database could not be opened (nil = fine). Reviews and
    /// findings then live in memory only.
    @Published public private(set) var databaseError: String?

    /// Set by `configure(terminals:)` from the app's `onAppear`; nil until then.
    public private(set) var terminals: TerminalStore?
    public private(set) var broker: Broker?
    public private(set) weak var control: ControlServer?
    public let databasePath: String
    /// How reviews are done (`pr_review_instructions`): `pr-review/` beside
    /// the database.
    public let instructions: ReviewInstructions

    let database: PullRequestDatabase?
    let gh: GitHubCLI
    /// Writes the summary comment at post time (`ReviewSummaryWriter`);
    /// replaced in tests.
    var writeSummary: (ReviewVerdict, [Finding]) async -> String = ReviewSummaryWriter.write
    /// PR detail per review id, from `startReview` (the reviewer's
    /// `pr_context`, the post's changed-file set). Not persisted.
    var detailCache: [String: PullRequestDetail] = [:]
    /// Reviews whose first pass is running: findings filed now are
    /// `.reviewer`; after the `VERDICT:` report they are `.discussion`.
    var awaitingFirstPass: Set<String> = []
    private var remoteCache: [UUID: GitHubRemote?] = [:]
    /// `gh api user` once per host for the app's lifetime.
    private var loginByHost: [String: String] = [:]
    private var seenMessageIDs: Set<String> = []
    private var subscriptions: Set<AnyCancellable> = []
    private var reconcileScheduled = false

    /// `<App Support>/<namespace>/pull-requests.sqlite`.
    public static var defaultDatabasePath: String {
        Persistence.stateDirectory.appendingPathComponent("pull-requests.sqlite").path
    }

    public convenience init(databasePath: String) {
        self.init(databasePath: databasePath, gh: GitHubCLI())
    }

    /// Test seam: an injected `gh`.
    init(databasePath: String, gh: GitHubCLI) {
        self.databasePath = databasePath
        self.gh = gh
        instructions = ReviewInstructions(directory: URL(fileURLWithPath: databasePath).deletingLastPathComponent().appendingPathComponent("pr-review"))
        var opened: PullRequestDatabase?
        do {
            opened = try PullRequestDatabase(at: URL(fileURLWithPath: databasePath))
        } catch {
            Log.info("pull-requests: database open failed: \(error.localizedDescription)")
            databaseError = error.localizedDescription
        }
        database = opened
        if let database {
            reviews = database.reviews()
            findings = database.findings()
        }
    }

    public func configure(terminals: TerminalStore) {
        configure(terminals: terminals, broker: nil)
    }

    /// `broker` lets the store read the reviewers' `VERDICT:` reports. Pass
    /// the app's `Broker` (the same one `ControlServer` records into).
    public func configure(terminals: TerminalStore, broker: Broker?) {
        self.terminals = terminals
        self.broker = broker
        subscriptions.removeAll()
        // objectWillChange fires before the mutation: hop one tick.
        terminals.objectWillChange
            .sink { [weak self] _ in self?.scheduleReconcile() }
            .store(in: &subscriptions)
        if let broker {
            broker.objectWillChange
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.drainInbox() }
                }
                .store(in: &subscriptions)
        }
        scheduleReconcile()
    }

    /// Register the per-project reviewer inbox (`pr-review:<8hex>`) on the
    /// control server so reviewers can address the app. Call once the
    /// server is up; `startReview` registers again for its project (cheap,
    /// idempotent) so a project added later is covered.
    public func attachControlPlane(_ control: ControlServer) {
        self.control = control
        for root in terminals?.roots ?? [] { registerInbox(projectID: root.id) }
    }

    private func registerInbox(projectID: UUID) {
        control?.registerVirtualInbox(projectID: projectID, label: PullRequestAddress.label, inbox: PullRequestAddress.inboxID(projectID: projectID))
    }

    // MARK: Project → GitHub

    /// `origin`'s owner/repo, nil when the project has no GitHub remote.
    /// Reads `.git/config` once per project (no subprocess; body-safe).
    public func remote(for project: RootProject) -> GitHubRemote? {
        if let cached = remoteCache[project.id] { return cached }
        let parsed = PullRequestGit.originURL(repoPath: project.cwd).flatMap(GitHubRemote.parse(originURL:))
        remoteCache[project.id] = .some(parsed)
        return parsed
    }

    /// Forget the cached remote (the user changed `origin`).
    public func invalidateRemote(for project: RootProject) {
        remoteCache[project.id] = nil
    }

    // MARK: Pull requests (read through `gh`)

    public func refresh(project: RootProject) async {
        reconcileSessions()
        guard let remote = remote(for: project) else {
            refreshErrors[project.id] = PullRequestError.noGitHubRemote.errorDescription
            return
        }
        guard !refreshing.contains(project.id) else { return }
        refreshing.insert(project.id)
        defer { refreshing.remove(project.id) }
        let gh = self.gh
        let knownLogin = loginByHost[remote.host]
        do {
            let (login, open, merged) = try await Self.offMain {
                // The login first: it marks `reviewRequested` on the lists.
                // Unknown login is not an error, the lists still load.
                let login = knownLogin ?? (try? gh.login(host: remote.host))
                let open = try gh.listPullRequests(remote: remote, state: .open, limit: 50, login: login)
                let merged = try gh.listPullRequests(remote: remote, state: .merged, limit: 10, login: login)
                return (login, open, merged)
            }
            if let login {
                loginByHost[remote.host] = login
                logins[project.id] = login
            }
            pullRequests[project.id] = open
            mergedPullRequests[project.id] = merged
            lastRefreshed[project.id] = Date()
            refreshErrors[project.id] = nil
        } catch {
            refreshErrors[project.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Whether the user wrote this review's pull request, from what is
    /// already known (no `gh` call: body-safe). GitHub then takes only a
    /// comment (`ReviewVerdict.postable`); `postReview` asks `gh` itself.
    public func isOwnPullRequest(_ review: ReviewRecord) -> Bool {
        let listed = (pullRequests[review.projectID] ?? []) + (mergedPullRequests[review.projectID] ?? [])
        guard let author = detailCache[review.id]?.summary.author ?? listed.first(where: { $0.number == review.number })?.author else { return false }
        return ReviewVerdict.isOwn(author: author, login: logins[review.projectID] ?? loginByHost[review.remote.host])
    }

    /// The user's login on `host`, asked once (nil when `gh` can't say).
    func login(host: String) async -> String? {
        if let known = loginByHost[host] { return known }
        let gh = self.gh
        guard let login = try? await Self.offMain({ try gh.login(host: host) }) else { return nil }
        loginByHost[host] = login
        return login
    }

    /// The user's `gh` login for the project's host, once `refresh` ran.
    public func gitHubLogin(project: RootProject) -> String? {
        logins[project.id]
    }

    public func detail(project: RootProject, number: Int) async throws -> PullRequestDetail {
        guard let remote = remote(for: project) else { throw PullRequestError.noGitHubRemote }
        let gh = self.gh
        let login = loginByHost[remote.host]
        return try await Self.offMain { try gh.pullRequest(remote: remote, number: number, login: login) }
    }

    /// The PR as the reviewer and the post see it: cached from
    /// `startReview`, else fetched (after an app relaunch).
    public func contextDetail(review: ReviewRecord) async throws -> PullRequestDetail {
        if let cached = detailCache[review.id] { return cached }
        let gh = self.gh
        let remote = review.remote
        let number = review.number
        let fetched = try await Self.offMain { try gh.pullRequest(remote: remote, number: number) }
        detailCache[review.id] = fetched
        return fetched
    }

    // MARK: Reviews

    /// Latest review of this PR in this project, any head, any status.
    public func review(project: RootProject, number: Int) -> ReviewRecord? {
        reviews.first { $0.projectID == project.id && $0.number == number }
    }

    public func review(id: String) -> ReviewRecord? {
        reviews.first { $0.id == id }
    }

    /// The review a reviewer terminal belongs to (for the MCP tools, which
    /// identify themselves by session id).
    public func review(sessionID: UUID) -> ReviewRecord? {
        reviews.first { $0.sessionID == sessionID }
    }

    /// Check out `refs/pull/<n>/head` in a sibling worktree, boot the
    /// reviewer terminal there with the engine / agent / model / effort
    /// picked, deliver the first-pass brief, and record the review.
    ///
    /// `agent` nil = the bundled `orc-pr-reviewer` preset (written into the
    /// worktree's `.claude/agents/` by `ProjectInitializer`).
    ///
    /// Start-again rule: a `.detached` review of the same PR **and the same
    /// head** is reused — the worktree is checked out again only if its
    /// folder is gone, a new reviewer is spawned, the findings, summary and
    /// verdicts stay, the session-bound state (session id, first-pass
    /// clock) resets. Any other live or detached review of the PR (a moved
    /// head) is discarded first and a new record is created.
    public func startReview(project: RootProject, detail: PullRequestDetail, engine: AgentEngine, agent: String?, model: String?, effort: String?) async throws -> ReviewRecord {
        guard let terminals else { throw PullRequestError.invalidArgument("PullRequestStore is not configured with a TerminalStore") }
        guard let remote = remote(for: project) else { throw PullRequestError.noGitHubRemote }
        reconcileSessions()
        registerInbox(projectID: project.id)

        let number = detail.summary.number
        let headSHA = detail.summary.headSHA
        let baseRef = detail.summary.baseRef
        let baseRefOid = detail.summary.baseSHA
        let repoPath = project.cwd

        let plan = Self.startPlan(reviews: reviews, projectID: project.id, number: number, headSHA: headSHA)
        for old in plan.discard { try? await discardReview(review: old) }

        var record: ReviewRecord
        if let reusable = plan.reuse {
            let folderExists = reusable.worktreePath.map { FileManager.default.fileExists(atPath: $0) } ?? false
            var reuse = Self.prepareForStartAgain(reusable, engine: engine, model: model, effort: effort)
            if !folderExists {
                let checkout = try await Self.offMain {
                    try PullRequestGit.checkout(repoPath: repoPath, number: number, headSHA: headSHA, baseRef: baseRef, baseRefOid: baseRefOid)
                }
                reuse.worktreePath = checkout.path
                reuse.branch = checkout.branch
                reuse.baseSHA = checkout.baseSHA ?? reuse.baseSHA
            }
            record = reuse
        } else {
            let checkout = try await Self.offMain {
                try PullRequestGit.checkout(repoPath: repoPath, number: number, headSHA: headSHA, baseRef: baseRef, baseRefOid: baseRefOid)
            }
            record = ReviewRecord(
                projectID: project.id,
                remote: remote,
                number: number,
                headSHA: headSHA,
                baseRef: baseRef,
                baseSHA: checkout.baseSHA,
                worktreePath: checkout.path,
                branch: checkout.branch,
                engine: engine,
                model: model,
                effort: effort,
                status: .starting
            )
        }
        guard let worktreePath = record.worktreePath else { throw PullRequestError.invalidArgument("the review has no worktree") }

        // The project's copies first, so an edited reviewer agent is the one
        // the reviewer gets; `initialize` then fills in only what is still
        // missing from the bundle. How to review is not a file here: it is
        // `pr_review_instructions`, read fresh from `instructions`.
        ProjectInitializer.mirrorLocalClaudeFiles(from: repoPath, into: worktreePath)
        ProjectInitializer.initialize(projectRoot: worktreePath)

        var resolvedAgent = agent?.trimmingCharacters(in: .whitespaces)
        if resolvedAgent?.isEmpty ?? true { resolvedAgent = "orc-pr-reviewer" }
        if let name = resolvedAgent {
            let file = (worktreePath as NSString).appendingPathComponent(".claude/agents/\(name).md")
            if !FileManager.default.fileExists(atPath: file) {
                Log.info("pull-requests: agent file \(file) missing, starting a plain \(engine.label)")
                resolvedAgent = nil
            }
        }
        record.agent = resolvedAgent
        detailCache[record.id] = detail
        save(record)

        let brief = PullRequestBrief.firstPass(review: record, detail: detail, address: PullRequestAddress.managerAddress(projectID: project.id))
        let session = terminals.addClaudeChild(
            ofRoot: project,
            inWorktree: worktreePath,
            branch: record.branch,
            customTitle: "PR #\(number) review",
            agent: resolvedAgent,
            model: model,
            effort: effort,
            engine: engine,
            firstPrompt: brief,
            // Dependencies installed like an agent worktree's, so the
            // reviewer can build, test and run the PR.
            startupCommandPrefix: Worktrees.detectNodePackageManager(repoPath: worktreePath)?.installCommand,
            autoSelect: false
        )
        record.sessionID = session.id
        record.status = .active
        record.firstPassStartedAt = Date()
        awaitingFirstPass.insert(record.id)
        save(record)
        project.refreshLinkedWorktrees()
        return record
    }

    /// The start-again rule as data: the one review of this PR to reuse
    /// (detached, same head) and the live / detached ones to discard
    /// (another head, or a reviewer that is still around). Posted and
    /// discarded reviews are history and stay untouched.
    static func startPlan(reviews: [ReviewRecord], projectID: UUID, number: Int, headSHA: String) -> (reuse: ReviewRecord?, discard: [ReviewRecord]) {
        let ofPR = reviews.filter { $0.projectID == projectID && $0.number == number }
        let reuse = ofPR.first { $0.status == .detached && $0.headSHA == headSHA }
        let discard = ofPR.filter { $0.id != reuse?.id && ($0.status == .starting || $0.status == .active || $0.status == .detached) }
        return (reuse, discard)
    }

    /// A detached review about to get a new reviewer: the picked engine /
    /// model / effort apply, the session-bound state resets, findings,
    /// summary and verdicts (and the worktree, if present) stay.
    static func prepareForStartAgain(_ review: ReviewRecord, engine: AgentEngine, model: String?, effort: String?) -> ReviewRecord {
        var r = review
        r.engine = engine
        r.model = model
        r.effort = effort
        r.sessionID = nil
        r.firstPassFinishedAt = nil
        r.firstPassStartedAt = Date()
        r.status = .starting
        return r
    }

    /// Deliver the first-pass brief again. A paused reviewer (rehydrated
    /// after an app relaunch) resumes first and gets the brief once ready.
    public func rerunFirstPass(review: ReviewRecord) async throws {
        let session = try reviewerSession(for: review)
        let detail = try await contextDetail(review: review)
        guard var current = self.review(id: review.id) else { throw PullRequestError.reviewNotFound }
        let brief = PullRequestBrief.firstPass(review: current, detail: detail, address: PullRequestAddress.managerAddress(projectID: current.projectID))
        current.firstPassFinishedAt = nil
        current.firstPassStartedAt = Date()
        save(current)
        awaitingFirstPass.insert(current.id)
        if session.view == nil {
            terminals?.resumeIfPaused(session, firstPrompt: brief)
        } else {
            session.view?.feedInput(brief, submit: true)
        }
    }

    /// Type text at the reviewer's prompt (bracketed paste, no Enter) and
    /// focus the terminal — "Ask the reviewer" on a selection. A paused
    /// reviewer resumes first; the text lands once its prompt is ready.
    public func typeIntoReviewer(review: ReviewRecord, text: String) throws {
        let session = try reviewerSession(for: review)
        terminals?.selectedID = session.id
        if let view = session.view {
            view.feedInput(text, submit: false)
            return
        }
        let previous = session.claudeReadyHandler
        session.claudeReadyHandler = { [weak session] in
            previous?()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
                session?.view?.feedInput(text, submit: false)
            }
        }
        terminals?.resumeIfPaused(session)
    }

    /// Resume a reviewer that rehydrated paused (after an app relaunch)
    /// in place, without changing the Projects selection; the reviewer
    /// pane embeds the terminal itself. No-op when it is running.
    ///
    /// A resumed reviewer is a fresh agent at an empty prompt, so a first
    /// pass that never finished (`firstPassFinishedAt == nil`, status
    /// `.starting` / `.active`) is re-armed: the brief is typed again once
    /// the agent is ready and the report is awaited. The brief needs the
    /// PR detail (cached while the app ran, fetched again after a
    /// relaunch), so the resume itself follows in a task; if the detail
    /// cannot be read the reviewer still resumes, without the brief, and
    /// the operator can Re-run.
    public func resumeReviewer(review: ReviewRecord) throws {
        let session = try reviewerSession(for: review)
        guard session.view == nil else { return }
        Task { @MainActor [weak self, weak session] in
            guard let self, let session, session.view == nil else { return }
            var brief: String?
            do {
                brief = try await self.rearmFirstPassIfUnfinished(review: review)
            } catch {
                Log.info("pull-requests: resume could not re-arm the first pass of #\(review.number): \(error.localizedDescription)")
            }
            self.terminals?.resumeIfPaused(session, firstPrompt: brief)
        }
    }

    /// The first pass to deliver again on resume, or nil when the review
    /// has its report (or is past reviewing). Restarts the first-pass
    /// clock and awaits the report. Separated from the terminal so it is
    /// testable without one.
    func rearmFirstPassIfUnfinished(review: ReviewRecord) async throws -> String? {
        guard var current = self.review(id: review.id), Self.needsFirstPass(current) else { return nil }
        let detail = try await contextDetail(review: current)
        current.firstPassStartedAt = Date()
        save(current)
        awaitingFirstPass.insert(current.id)
        return PullRequestBrief.firstPass(review: current, detail: detail, address: PullRequestAddress.managerAddress(projectID: current.projectID))
    }

    /// A review whose reviewer has not reported yet.
    static func needsFirstPass(_ review: ReviewRecord) -> Bool {
        review.firstPassFinishedAt == nil && (review.status == .starting || review.status == .active)
    }

    /// The reviewer terminal while it is still in the tree (running or
    /// paused). Throws once the review is detached.
    private func reviewerSession(for review: ReviewRecord) throws -> TerminalSession {
        reconcileSessions()
        guard let terminals, let current = self.review(id: review.id), let sid = current.sessionID,
              let session = terminals.findSession(sid) else {
            throw PullRequestError.noReviewerSession
        }
        return session
    }

    public func setVerdict(review: ReviewRecord, verdict: ReviewVerdict?) {
        guard var current = self.review(id: review.id) else { return }
        current.verdict = verdict
        save(current)
    }

    public func setEditedSummary(review: ReviewRecord, text: String?) {
        guard var current = self.review(id: review.id) else { return }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        current.editedSummary = (trimmed?.isEmpty ?? true) ? nil : text
        save(current)
    }

    /// One `gh api` call: the review with its inline comments, plus plain
    /// comments for findings GitHub cannot anchor. Marks the record posted.
    /// The summary comment is written here, from the included findings
    /// (`writeSummary`), unless the operator wrote their own.
    public func postReview(review: ReviewRecord) async throws -> ReviewRecord {
        guard var current = self.review(id: review.id) else { throw PullRequestError.reviewNotFound }
        guard current.status != .posted else { return current }
        let list = findings(for: current)
        let detail = try await contextDetail(review: current)
        if ReviewVerdict.isOwn(author: detail.summary.author, login: await login(host: current.remote.host)),
           current.effectiveVerdict != .comment {
            current.verdict = .comment
            save(current)
        }
        if current.editedSummary == nil {
            current.summary = await writeSummary(current.effectiveVerdict, list.filter(\.included))
            save(current)
        }
        let changed = Set(detail.files.map(\.path))
        let payload = ReviewPostPayload.build(review: current, findings: list, changedPaths: changed)
        // The reviewer's reproduction tests go out with the review: pushed
        // to the PR's branch first, linked from the body (or carried as a
        // patch when they can't be pushed).
        let pushed = await pushReviewerTests(review: current)
        lastTestPush[current.id] = pushed.outcome
        // Appended to each attempt: folding rebuilds the body from the
        // "Outside the diff" heading on and would drop it.
        let testsSection = ReviewTestPush.section(pushed.outcome, prURL: detail.summary.url, branch: detail.summary.headRef, patch: pushed.patch)
        func withTests(_ body: String) -> String {
            guard let testsSection else { return body }
            return body.isEmpty ? testsSection : body + "\n\n" + testsSection
        }
        let gh = self.gh
        let remote = current.remote
        let number = current.number
        let commit = current.headSHA
        let body = withTests(payload.body)
        let posted: PostedReview
        do {
            posted = try await Self.offMain {
                try gh.postReview(remote: remote, number: number, commitID: commit, event: payload.event, body: body, comments: payload.comments)
            }
        } catch let error as PullRequestError {
            // GitHub refuses an anchor that is not part of the diff (422).
            // Fold every inline comment into the body and post once more.
            guard case .ghFailed(_, let output) = error, !payload.comments.isEmpty,
                  GitHubCLI.isAnchorRejection(output) else { throw error }
            let folded = payload.foldingCommentsIntoBody(findings: list)
            let foldedBody = withTests(folded.body)
            posted = try await Self.offMain {
                try gh.postReview(remote: remote, number: number, commitID: commit, event: folded.event, body: foldedBody, comments: [])
            }
        }
        current.verdict = current.effectiveVerdict
        current.status = .posted
        current.postedReviewID = posted.id
        current.postedURL = posted.htmlURL
        current.postedAt = Date()
        save(current)
        // The review is out: its reviewer and worktree are done. The record
        // and findings stay; posted diffs read from the project's repo.
        do { try await discardReview(review: current) } catch {
            Log.info("pull-requests: cleanup after posting #\(number) failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
        return self.review(id: current.id) ?? current
    }

    /// What happened to each review's tests at its last post (this launch).
    @Published public private(set) var lastTestPush: [String: TestPushOutcome] = [:]

    /// The reviewer's commits on top of the PR head, for the compose screen.
    public func reviewerCommits(review: ReviewRecord) async -> [ReviewerCommit] {
        guard let worktree = try? worktree(of: review) else { return [] }
        let head = review.headSHA
        return (try? await Self.offMain { PullRequestGit.reviewerCommits(worktree: worktree, head: head) }) ?? []
    }

    /// Push the reviewer's test commits to the PR's branch when it's safe
    /// (`ReviewTestPush.decide`); the patch when they stay local.
    private func pushReviewerTests(review: ReviewRecord) async -> (outcome: TestPushOutcome, patch: String?) {
        guard let worktree = try? worktree(of: review) else { return (.none, nil) }
        let head = review.headSHA
        let commits = await reviewerCommits(review: review)
        guard !commits.isEmpty else { return (.none, nil) }
        let gh = self.gh
        let remote = review.remote
        let number = review.number
        do {
            let target = try await Self.offMain { try gh.pushTarget(remote: remote, number: number) }
            let local = try await Self.offMain { () -> (head: String, origin: String?) in
                let r = Worktrees.runGit(args: ["rev-parse", "HEAD"], cwd: worktree)
                return (r.stdout.trimmingCharacters(in: .whitespacesAndNewlines), PullRequestGit.originURL(repoPath: worktree))
            }
            switch ReviewTestPush.decide(commits: commits, target: target, reviewHead: head, localHead: local.head, originURL: local.origin) {
            case .nothing:
                return (.none, nil)
            case .alreadyPushed:
                return (.pushed(commits), nil)
            case .push(let to, let branch):
                try await Self.offMain { try PullRequestGit.pushTests(worktree: worktree, remote: to, branch: branch) }
                Log.info("pull-requests: pushed \(commits.count) test commit(s) to \(branch) for #\(number)")
                return (.pushed(commits), nil)
            case .refuse(let reason):
                return await notPushed(reason, commits: commits, worktree: worktree, head: head)
            }
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.info("pull-requests: test push for #\(number) failed: \(reason)")
            return await notPushed("the push failed (\(reason))", commits: commits, worktree: worktree, head: head)
        }
    }

    private func notPushed(_ reason: String, commits: [ReviewerCommit], worktree: String, head: String) async -> (outcome: TestPushOutcome, patch: String?) {
        let patch = try? await Self.offMain { PullRequestGit.testPatch(worktree: worktree, head: head) }
        return (.notPushed(reason: reason, commits: commits), patch)
    }

    /// Close the reviewer terminal, remove the worktree, mark discarded.
    public func discardReview(review: ReviewRecord) async throws {
        guard var current = self.review(id: review.id) else { throw PullRequestError.reviewNotFound }
        if let terminals, let sid = current.sessionID, let session = terminals.findSession(sid) {
            terminals.remove(session)
        }
        current.sessionID = nil
        awaitingFirstPass.remove(current.id)
        var gitError: Error?
        if let root = terminals?.findRoot(current.projectID) {
            let repoPath = root.cwd
            let worktreePath = current.worktreePath
            let branch = current.branch
            let number = current.number
            do {
                try await Self.offMain {
                    try PullRequestGit.discard(repoPath: repoPath, worktreePath: worktreePath, branch: branch, number: number)
                }
            } catch {
                gitError = error
            }
            root.refreshLinkedWorktrees()
        }
        if current.status != .posted { current.status = .discarded }
        if gitError == nil { current.worktreePath = nil }
        save(current)
        // A discarded review is never reused (start-again only reuses
        // `.detached`), so its findings go with it; a posted review keeps
        // them as the record of what went out.
        if current.status == .discarded {
            do { try database?.deleteFindings(reviewID: current.id) } catch { Log.info("pull-requests: delete findings failed: \(error.localizedDescription)") }
            findings[current.id] = nil
        }
        if let gitError { throw gitError }
    }

    // MARK: Findings

    public func findings(for review: ReviewRecord) -> [Finding] {
        findings[review.id] ?? []
    }

    @discardableResult
    public func addFinding(review: ReviewRecord, severity: FindingSeverity, title: String, path: String?, line: Int?, body: String, evidence: String?, origin: FindingOrigin) throws -> Finding {
        guard self.review(id: review.id) != nil else { throw PullRequestError.reviewNotFound }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw PullRequestError.invalidArgument("title is required") }
        guard !cleanBody.isEmpty else { throw PullRequestError.invalidArgument("body is required") }
        let cleanPath = Self.normalizedPath(path)
        let finding = Finding(
            reviewID: review.id,
            severity: severity,
            title: cleanTitle,
            path: cleanPath,
            line: cleanPath == nil ? nil : line.flatMap { $0 > 0 ? $0 : nil },
            body: cleanBody,
            evidence: evidence?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            origin: origin
        )
        try database?.upsertFinding(finding)
        findings[review.id, default: []].append(finding)
        touch(reviewID: review.id)
        return finding
    }

    public func updateFinding(id: String, severity: FindingSeverity? = nil, title: String? = nil, path: String?? = nil, line: Int?? = nil, body: String? = nil, editedBody: String?? = nil, evidence: String?? = nil, included: Bool? = nil) throws -> Finding {
        guard var f = finding(id: id) else { throw PullRequestError.findingNotFound }
        if let severity { f.severity = severity }
        if let title {
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { throw PullRequestError.invalidArgument("title cannot be empty") }
            f.title = t
        }
        if let path { f.path = Self.normalizedPath(path) }
        if let line { f.line = line.flatMap { $0 > 0 ? $0 : nil } }
        if f.path == nil { f.line = nil }
        if let body {
            let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !b.isEmpty else { throw PullRequestError.invalidArgument("body cannot be empty") }
            f.body = b
        }
        if let editedBody {
            let e = editedBody?.trimmingCharacters(in: .whitespacesAndNewlines)
            f.editedBody = (e?.isEmpty ?? true) ? nil : editedBody
        }
        if let evidence { f.evidence = evidence?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        if let included { f.included = included }
        f.updatedAt = Date()
        try database?.upsertFinding(f)
        if var list = findings[f.reviewID], let idx = list.firstIndex(where: { $0.id == f.id }) {
            list[idx] = f
            findings[f.reviewID] = list
        }
        touch(reviewID: f.reviewID)
        return f
    }

    public func deleteFinding(id: String) throws {
        guard let f = finding(id: id) else { throw PullRequestError.findingNotFound }
        try database?.deleteFinding(id: id)
        findings[f.reviewID]?.removeAll { $0.id == id }
        touch(reviewID: f.reviewID)
    }

    public func finding(id: String) -> Finding? {
        for (_, list) in findings {
            if let f = list.first(where: { $0.id == id }) { return f }
        }
        return nil
    }

    /// Origin for a finding the reviewer files now: `.reviewer` during the
    /// first pass (until its `VERDICT:` report lands), `.discussion` after.
    public func reviewerOrigin(for review: ReviewRecord) -> FindingOrigin {
        if awaitingFirstPass.contains(review.id) { return .reviewer }
        return review.suggestedVerdict == nil ? .reviewer : .discussion
    }

    // MARK: Code

    /// Diff of one file between the pinned base (`ReviewRecord.baseSHA`)
    /// and the head, from the review's worktree; `wholeFile` keeps every
    /// unchanged line.
    public func diff(review: ReviewRecord, path: String, wholeFile: Bool = false) async throws -> FileDiff {
        let worktree = try await diffRepo(of: review)
        let current = self.review(id: review.id) ?? review
        let baseSHA = current.baseSHA
        let baseRef = current.baseRef
        let head = current.headSHA
        guard let clean = Self.normalizedPath(path) else { throw PullRequestError.invalidArgument("path is required") }
        return try await Self.offMain { try PullRequestGit.diff(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef, head: head, path: clean, context: wholeFile ? FileDiff.wholeFileContext : 3) }
    }

    /// Every changed file's diff (pinned base...head) in one git call, keyed
    /// by path.
    public func diffAll(review: ReviewRecord) async throws -> [String: FileDiff] {
        let worktree = try await diffRepo(of: review)
        let current = self.review(id: review.id) ?? review
        let baseSHA = current.baseSHA
        let baseRef = current.baseRef
        let head = current.headSHA
        return try await Self.offMain { try PullRequestGit.diffAll(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef, head: head) }
    }

    /// Paths changed in the PR (pinned base...head) from the worktree.
    public func changedPaths(review: ReviewRecord) async throws -> [PullRequestFile] {
        let worktree = try await diffRepo(of: review)
        let current = self.review(id: review.id) ?? review
        let baseSHA = current.baseSHA
        let baseRef = current.baseRef
        let head = current.headSHA
        return try await Self.offMain { try PullRequestGit.changedFiles(worktree: worktree, baseSHA: baseSHA, baseRef: baseRef, head: head) }
    }

    /// Whole-file contents at the PR head (for "Open any file").
    public func fileContents(review: ReviewRecord, path: String) async throws -> String {
        let worktree = try worktree(of: review)
        guard let clean = Self.normalizedPath(path) else { throw PullRequestError.invalidArgument("path is required") }
        let full = (worktree as NSString).appendingPathComponent(clean)
        return try await Self.offMain {
            guard FileManager.default.fileExists(atPath: full) else {
                throw PullRequestError.invalidArgument("\(clean) is not in the PR head")
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: full))
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Where a review's diffs are read: its worktree, or once that is gone
    /// (a posted review's is removed) the project's repo, which shares the
    /// object store; the head is fetched by SHA if it was pruned.
    private func diffRepo(of review: ReviewRecord) async throws -> String {
        if let path = try? worktree(of: review) { return path }
        guard let current = self.review(id: review.id), current.status == .posted,
              let repo = terminals?.findRoot(current.projectID)?.cwd else { return try worktree(of: review) }
        let head = current.headSHA
        try await Self.offMain { try PullRequestGit.ensureCommit(repoPath: repo, sha: head) }
        return repo
    }

    private func worktree(of review: ReviewRecord) throws -> String {
        guard let current = self.review(id: review.id), let path = current.worktreePath,
              FileManager.default.fileExists(atPath: path) else {
            throw PullRequestError.invalidArgument("The review's worktree is gone")
        }
        return path
    }

    /// Repo-relative, no leading slash, no `..` segments; nil when empty.
    static func normalizedPath(_ raw: String?) -> String? {
        guard var p = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
        while p.hasPrefix("./") || p.hasPrefix("/") {
            if p.hasPrefix("./") { p.removeFirst(2) } else { p.removeFirst() }
        }
        guard !p.isEmpty, !p.split(separator: "/").contains("..") else { return nil }
        return p
    }

    // MARK: Reviewer session + report

    /// Reviews whose terminal left the tree become `.detached` (draft
    /// still editable, no more findings from the reviewer).
    public func reconcileSessions() {
        guard let terminals else { return }
        for r in reviews where (r.status == .starting || r.status == .active) {
            guard let sid = r.sessionID else { continue }
            if terminals.findSession(sid) == nil {
                var copy = r
                copy.status = .detached
                copy.sessionID = nil
                awaitingFirstPass.remove(copy.id)
                save(copy)
            }
        }
    }

    private func scheduleReconcile() {
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.reconcileScheduled = false
            self.reconcileSessions()
        }
    }

    /// Read the project inboxes: a `result` from a reviewer session with a
    /// `VERDICT:` first line sets `suggestedVerdict` and ends the first
    /// pass. The lines below it are a note to the operator, not the
    /// summary comment (that is written at post time).
    func drainInbox() {
        guard let broker else { return }
        let projectIDs = Set(reviews.filter { $0.status == .active || $0.status == .starting }.map(\.projectID))
        for pid in projectIDs {
            let inbox = PullRequestAddress.inboxID(projectID: pid)
            for m in broker.recent(for: inbox, limit: 50) where !seenMessageIDs.contains(m.id) {
                seenMessageIDs.insert(m.id)
                guard m.type == "result", let sid = m.fromSessionID else { continue }
                handleReport(from: sid, content: m.content)
            }
        }
    }

    /// Apply one reviewer report (the handler tests call this directly).
    func handleReport(from sessionID: UUID, content: String) {
        guard var current = review(sessionID: sessionID), let report = PullRequestReport.parse(content) else { return }
        current.suggestedVerdict = report.verdict
        current.firstPassFinishedAt = Date()
        awaitingFirstPass.remove(current.id)
        save(current)
    }

    // MARK: Persistence

    func save(_ record: ReviewRecord) {
        var r = record
        r.updatedAt = Date()
        do { try database?.upsertReview(r) } catch { Log.info("pull-requests: save review failed: \(error.localizedDescription)") }
        if let idx = reviews.firstIndex(where: { $0.id == r.id }) {
            reviews[idx] = r
        } else {
            reviews.insert(r, at: 0)
            reviews.sort { $0.createdAt > $1.createdAt }
        }
    }

    private func touch(reviewID: String) {
        guard let r = review(id: reviewID) else { return }
        save(r)
    }

    /// Test seam: a review in the store without git or a terminal.
    func insertForTesting(_ record: ReviewRecord, detail: PullRequestDetail? = nil) {
        save(record)
        if let detail { detailCache[record.id] = detail }
    }

    nonisolated static func offMain<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    nonisolated static func offMain<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated) { work() }.value
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
