import AppKit
import Foundation
import OrchestratorCore

/// What the store needs to know about a project.
public struct DocsProject: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let mainCheckout: URL
    /// The project's default branch when it is set; nil resolves it from the repository.
    public var defaultBranch: String?

    public init(id: UUID, mainCheckout: URL, defaultBranch: String? = nil) {
        self.id = id
        self.mainCheckout = mainCheckout
        self.defaultBranch = defaultBranch
    }

    @MainActor
    public init(_ root: RootProject) {
        self.init(id: root.id, mainCheckout: URL(fileURLWithPath: root.cwd, isDirectory: true),
                  defaultBranch: root.defaultBranch.flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// The project docs of every open project: where each project's docs are, the auto-commit that
/// keeps `project-docs` current, and a counter pages reload on. One per app, an `@EnvironmentObject`.
///
/// Git never runs on main and never from a view body: `refresh` starts a detached task and
/// publishes when it is back. Views call it from `.task`.
@MainActor
public final class ProjectDocsStore: ObservableObject {
    public enum Activity: Equatable, Sendable {
        case settingUp, migrating
    }

    /// Where each project's docs are; no entry until the first `refresh` is back.
    @Published public private(set) var states: [UUID: DocsCheckout.State] = [:]
    /// Each project's docs folder, relative to its main checkout (`DocsSettings.folder`).
    @Published public private(set) var folders: [UUID: String] = [:]
    /// What the last auto-commit pass did.
    @Published public private(set) var outcomes: [UUID: DocsAutoCommit.Outcome] = [:]
    /// Goes up whenever a file under the docs folder changes: pages reload on it.
    @Published public private(set) var revisions: [UUID: Int] = [:]
    /// Set up or migrate under way.
    @Published public private(set) var activity: [UUID: Activity] = [:]
    /// Why the last set up or migrate refused or failed, as git and the checkout said it.
    @Published public private(set) var errors: [UUID: String] = [:]
    /// What the last migrate did (the removal commit, the branches that still carry a copy).
    @Published public private(set) var migrations: [UUID: DocsMigration] = [:]

    /// Where each ready project's docs branch stands against its remote (`DocsSync.status`,
    /// read off main after every commit pass, publish and refresh).
    @Published public private(set) var syncs: [UUID: DocsSyncStatus] = [:]
    /// Why the last push failed, as git worded it; gone once a push succeeds.
    @Published public private(set) var pushErrors: [UUID: String] = [:]
    /// Why Publish failed, as git worded it.
    @Published public private(set) var publishErrors: [UUID: String] = [:]
    /// Publish or Commit now under way.
    @Published public private(set) var syncActivity: [UUID: SyncActivity] = [:]
    /// What a migration left behind in the code (`DocsCheckout.leftovers`), until dismissed.
    /// Only for a project whose default branch carries the migration's commit.
    @Published public private(set) var leftovers: [UUID: DocsLeftovers] = [:]
    /// A leftovers scan under way.
    @Published public private(set) var scanningLeftovers: Set<UUID> = []

    public enum SyncActivity: Equatable, Sendable {
        case publishing, committing
    }

    /// The projects the page server (`DocsPageScheme`) may serve.
    public let pageRoots = DocsPageRoots()

    private let checkout: DocsCheckout
    private let settingsDirectory: URL?
    private let commitsAutomatically: Bool
    private let commitDebounce: TimeInterval
    private let reloadDebounce: TimeInterval
    private var projects: [UUID: DocsProject] = [:]
    private var navigations: [UUID: ProjectDocsNavigation] = [:]
    private var autoCommits: [UUID: DocsAutoCommit] = [:]
    private var watchers: [UUID: DocsFolderWatcher] = [:]
    private var refreshing: Set<UUID> = []
    private var activation: NSObjectProtocol?
    private var ownersChange: NSObjectProtocol?
    /// Projects whose leftovers were looked for in this run of the app.
    private var leftoversChecked: Set<UUID> = []

    /// - `settingsDirectory`: where `DocsSettings` are read from; nil is App Support.
    /// - `commitsAutomatically`: off keeps the store from committing (previews, tests).
    public init(checkout: DocsCheckout = DocsCheckout(), settingsDirectory: URL? = nil, commitsAutomatically: Bool = true,
                commitDebounce: TimeInterval = 3, reloadDebounce: TimeInterval = 0.4, refreshesOnActivate: Bool = true) {
        self.checkout = checkout
        self.settingsDirectory = settingsDirectory
        self.commitsAutomatically = commitsAutomatically
        self.commitDebounce = commitDebounce
        self.reloadDebounce = reloadDebounce
        if refreshesOnActivate {
            activation = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshAll() }
            }
        }
        // `docs_feature_claim` (or an owner cleared) reaches the Features list at once:
        // the project's revision moves, and the page reads the owners again.
        ownersChange = NotificationCenter.default.addObserver(
            forName: FeatureOwners.didChange, object: nil, queue: nil
        ) { [weak self] note in
            guard let projectID = note.object as? UUID else { return }
            Task { @MainActor in self?.ownersChanged(projectID) }
        }
    }

    deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
        if let ownersChange { NotificationCenter.default.removeObserver(ownersChange) }
        for watcher in watchers.values { watcher.stop() }
        for commit in autoCommits.values { commit.stop() }
    }

    // MARK: - Reading

    public func state(of projectID: UUID) -> DocsCheckout.State? { states[projectID] }
    public func revision(of projectID: UUID) -> Int { revisions[projectID] ?? 0 }
    /// The docs folder relative to the main checkout; the default until the settings are read.
    public func folder(of projectID: UUID) -> String { folders[projectID] ?? DocsSettings.defaultFolder }

    /// The docs folder of a project whose docs are ready.
    public func docs(of projectID: UUID) -> URL? {
        if case .ready(let docs) = states[projectID] { return docs }
        return nil
    }

    /// The project's in-page navigation. Publishes nothing, so it is safe to call from `body`.
    public func navigation(for projectID: UUID) -> ProjectDocsNavigation {
        if let navigation = navigations[projectID] { return navigation }
        let navigation = ProjectDocsNavigation()
        navigations[projectID] = navigation
        return navigation
    }

    /// The `orc-docs` URL of a file in the project's docs folder (`features/x/feature.md`).
    public func pageURL(projectID: UUID, docsPath: String, anchor: String? = nil) -> URL? {
        DocsPageURL.url(projectID: projectID, path: folder(of: projectID) + "/" + docsPath, anchor: anchor)
    }

    // MARK: - State

    /// Re-reads where the project's docs are, off main. Call on project open (`.task`), never from `body`.
    public func refresh(_ project: DocsProject) {
        Task { await refreshNow(project) }
    }

    /// `refresh`, awaited. A second call while one is under way returns what is known.
    @discardableResult
    public func refreshNow(_ project: DocsProject) async -> DocsCheckout.State? {
        projects[project.id] = project
        guard refreshing.insert(project.id).inserted else { return states[project.id] }
        defer { refreshing.remove(project.id) }
        let (folder, state) = await read(project)
        apply(state, folder: folder, to: project)
        return state
    }

    /// Every project seen so far (the app came to the front: a checkout may have moved).
    public func refreshAll() {
        for project in projects.values { refresh(project) }
    }

    /// Stops watching a project that was closed. The folder an agent launch reads
    /// (`DocsStateCache`) stays: the docs are where they were when the project is opened again.
    public func forget(_ projectID: UUID) {
        projects[projectID] = nil
        stopWatching(projectID)
        pageRoots.set(nil, for: projectID)
        states[projectID] = nil
    }

    // MARK: - Actions (operator-triggered)

    /// Sets the docs up: the `project-docs` branch checked out at `<project>/<folder>`.
    /// A failure is published in `errors`.
    public func setUp(_ project: DocsProject) async {
        await run(.settingUp, project) { checkout, folder in
            _ = try await checkout.setUp(mainCheckout: project.mainCheckout, folder: folder, defaultBranch: project.defaultBranch)
            return nil
        }
    }

    /// Moves the tracked docs folder of the default branch to `project-docs`. A refusal or
    /// failure is published in `errors`, what was done in `migrations`.
    public func migrate(_ project: DocsProject) async {
        await run(.migrating, project) { checkout, folder in
            try await checkout.migrate(mainCheckout: project.mainCheckout, folder: folder, defaultBranch: project.defaultBranch)
        }
    }

    public func dismissError(_ projectID: UUID) { errors[projectID] = nil }
    public func dismissMigration(_ projectID: UUID) { migrations[projectID] = nil }

    /// Commits the project's docs now, without waiting for the folder to go quiet
    /// (and pushes what the upstream lacks, when the branch has one).
    @discardableResult
    public func commitNow(_ projectID: UUID) async -> DocsAutoCommit.Outcome? {
        guard let commit = autoCommits[projectID], syncActivity[projectID] == nil else { return nil }
        syncActivity[projectID] = .committing
        let outcome = await commit.commitNow()
        record(outcome, for: projectID)
        await refreshSyncNow(projectID)
        syncActivity[projectID] = nil
        return outcome
    }

    /// The strip's state: held or failed commits first, then where the branch stands.
    public func syncState(of projectID: UUID) -> DocsSyncState? {
        DocsSyncState.make(status: syncs[projectID], outcome: outcomes[projectID], pushError: pushErrors[projectID])
    }

    /// The operator's Publish: `git push -u origin refs/heads/project-docs`, never forced.
    /// From then on auto-commit pushes. A failure is published in `publishErrors` as git worded it.
    public func publish(_ projectID: UUID) async {
        guard let docs = docs(of: projectID), syncActivity[projectID] == nil else { return }
        syncActivity[projectID] = .publishing
        publishErrors[projectID] = nil
        let sync = DocsSync(git: checkout.git)
        let failure = await Task.detached(priority: .userInitiated) { await sync.publish(docs: docs) }.value
        if let failure { publishErrors[projectID] = failure } else { pushErrors[projectID] = nil }
        await refreshSyncNow(projectID)
        syncActivity[projectID] = nil
    }

    public func dismissPublishError(_ projectID: UUID) { publishErrors[projectID] = nil }

    /// Reads where the docs branch stands again, off main.
    public func refreshSync(_ projectID: UUID) {
        Task { await refreshSyncNow(projectID) }
    }

    public func refreshSyncNow(_ projectID: UUID) async {
        guard let docs = docs(of: projectID) else { return }
        let sync = DocsSync(git: checkout.git)
        let status = await Task.detached(priority: .utility) { await sync.status(docs: docs) }.value
        guard self.docs(of: projectID) == docs else { return }
        if syncs[projectID] != status { syncs[projectID] = status }
    }

    // MARK: - Leftovers of a migration

    /// Looks again for what the migration left behind, and shows the notice again if it was dismissed.
    public func rescanLeftovers(_ project: DocsProject) async {
        await scanLeftovers(project, always: true)
    }

    /// Hides the notice until the next migrate or `rescanLeftovers`.
    public func dismissLeftovers(_ projectID: UUID) {
        leftovers[projectID] = nil
        setLeftoversDismissed(true, projectID)
    }

    private func setLeftoversDismissed(_ dismissed: Bool, _ projectID: UUID) {
        let directory = settingsDirectory
        Task.detached(priority: .utility) {
            var settings = DocsSettings.load(projectID: projectID, directory: directory)
            guard settings.leftoversDismissed != dismissed else { return }
            settings.leftoversDismissed = dismissed
            try? settings.save(projectID: projectID, directory: directory)
        }
    }

    /// `always`: after a migrate or on the operator's request (shown even when clean, and a
    /// dismissal is forgotten). Otherwise once per run, only for a migrated project, and
    /// only when something is left and the notice was not dismissed.
    private func scanLeftovers(_ project: DocsProject, always: Bool) async {
        guard scanningLeftovers.insert(project.id).inserted else { return }
        defer { scanningLeftovers.remove(project.id) }
        leftoversChecked.insert(project.id)
        let checkout = self.checkout
        let directory = settingsDirectory
        let found: DocsLeftovers? = await Task.detached(priority: .utility) {
            let settings = DocsSettings.load(projectID: project.id, directory: directory)
            if !always {
                if settings.leftoversDismissed { return nil }
                guard await checkout.wasMigrated(mainCheckout: project.mainCheckout, defaultBranch: project.defaultBranch) else { return nil }
            }
            let result = await checkout.leftovers(mainCheckout: project.mainCheckout, folder: settings.folder,
                                                  defaultBranch: project.defaultBranch)
            return always || !result.isEmpty ? result : nil
        }.value
        if always { setLeftoversDismissed(false, project.id) }
        if leftovers[project.id] != found { leftovers[project.id] = found }
    }

    // MARK: - Internals

    private func run(_ kind: Activity, _ project: DocsProject,
                     _ work: @escaping @Sendable (DocsCheckout, String) async throws -> DocsMigration?) async {
        guard activity[project.id] == nil else { return }
        projects[project.id] = project
        activity[project.id] = kind
        errors[project.id] = nil
        let checkout = self.checkout
        let directory = settingsDirectory
        let result: Result<DocsMigration?, Error> = await Task.detached(priority: .userInitiated) {
            let folder = DocsSettings.load(projectID: project.id, directory: directory).folder
            do { return .success(try await work(checkout, folder)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let migration):
            if let migration {
                migrations[project.id] = migration
                Task { await scanLeftovers(project, always: true) }
            }
        case .failure(let error):
            errors[project.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        let (folder, state) = await read(project)
        apply(state, folder: folder, to: project)
        activity[project.id] = nil
    }

    private func read(_ project: DocsProject) async -> (String, DocsCheckout.State) {
        let checkout = self.checkout
        let directory = settingsDirectory
        return await Task.detached(priority: .userInitiated) {
            let folder = DocsSettings.load(projectID: project.id, directory: directory).folder
            let state = await checkout.state(mainCheckout: project.mainCheckout, folder: folder, defaultBranch: project.defaultBranch)
            return (folder, state)
        }.value
    }

    private func apply(_ state: DocsCheckout.State, folder: String, to project: DocsProject) {
        // What an agent launch reads (the docs block of its prompt, `--add-dir`).
        DocsStateCache.set(projectID: project.id, state: state)
        if folders[project.id] != folder { folders[project.id] = folder }
        let changed = states[project.id] != state
        if changed { states[project.id] = state }
        switch state {
        case .ready(let docs):
            pageRoots.set(DocsPageRoot(mainCheckout: project.mainCheckout, docs: docs), for: project.id)
            if changed || watchers[project.id] == nil { startWatching(project, folder: folder, docs: docs) }
            refreshSync(project.id)
            if !leftoversChecked.contains(project.id) { Task { await scanLeftovers(project, always: false) } }
        case .notSetUp, .legacyFolderOnMain:
            pageRoots.set(nil, for: project.id)
            stopWatching(project.id)
            if syncs[project.id] != nil { syncs[project.id] = nil }
        }
    }

    private func startWatching(_ project: DocsProject, folder: String, docs: URL) {
        stopWatching(project.id)
        let id = project.id
        let watcher = DocsFolderWatcher(folder: docs, debounce: reloadDebounce) { [weak self] in
            Task { @MainActor in self?.bump(id) }
        }
        watchers[id] = watcher
        watcher.start()
        bump(id)
        guard commitsAutomatically else { return }
        let commit = DocsAutoCommit(
            mainCheckout: project.mainCheckout, folder: folder, debounce: commitDebounce, git: checkout.git,
            // On every pass, so an index that is out of date on its own (written by an older
            // app, or by the old Node tool) is rewritten and committed without another change.
            upkeep: { docs in try? KnowledgeBase(docs: docs).writeIndex() },
            onOutcome: { [weak self] outcome in
                Task { @MainActor in self?.record(outcome, for: id) }
            })
        autoCommits[id] = commit
        commit.start()
    }

    private func stopWatching(_ projectID: UUID) {
        watchers.removeValue(forKey: projectID)?.stop()
        autoCommits.removeValue(forKey: projectID)?.stop()
    }

    private func bump(_ projectID: UUID) {
        revisions[projectID, default: 0] += 1
    }

    private func ownersChanged(_ projectID: UUID) {
        guard projects[projectID] != nil else { return }
        bump(projectID)
    }

    private func record(_ outcome: DocsAutoCommit.Outcome, for projectID: UUID) {
        guard autoCommits[projectID] != nil else { return }
        switch outcome {
        case .committed(_, .failed(let reason)), .pushedPending(.failed(let reason)):
            if pushErrors[projectID] != reason { pushErrors[projectID] = reason }
        case .committed(_, .pushed), .pushedPending(.pushed):
            if pushErrors[projectID] != nil { pushErrors[projectID] = nil }
        default: break
        }
        if outcomes[projectID] != outcome { outcomes[projectID] = outcome }
        refreshSync(projectID)
    }
}
