import Foundation

// `InventoryProviding` over the real scanners (`Inventory/`): lockfiles +
// the checkout's local images per project, Nix + Homebrew + every local
// image for This Mac, FSEvents through `InventoryWatcher`. The app hands
// this to `SecurityStore.make`; tests use their own fakes.

public final class LiveInventoryProvider: InventoryProviding, @unchecked Sendable {
    let runner: ToolRunner
    let docker: DockerImageReader?
    let thisMac: ThisMacInventory
    private let lock = NSLock()
    private var watcher: InventoryWatcher?

    /// `docker` nil lists image references without reading them.
    public init(runner: ToolRunner = ToolRunner(), readImages: Bool = true) {
        self.runner = runner
        self.docker = readImages ? DockerImageReader(runner: runner) : nil
        self.thisMac = ThisMacInventory(runner: runner, docker: docker)
    }

    public func scan(projectID: UUID, checkoutPath: String) async -> InventoryScan {
        let result = await ProjectInventory.collect(projectID: projectID, checkoutPath: checkoutPath, docker: docker)
        var sources = result.files.map { ScannedSource(source: $0.path, kind: $0.kind.rawValue, count: $0.itemCount) }
        let listed = Set(sources.map(\.source))
        // OS packages read from an image share the Dockerfile's source;
        // their count rides on that file. Anything from a source the
        // scanner did not report (defensive) is added from the rows.
        for extra in InventoryScan.sources(from: result.items) where !listed.contains(extra.source) { sources.append(extra) }
        var problems = result.problems.map { ScanProblem(source: $0.source, message: $0.message) }
        var mitigations: [Mitigation] = []
        do {
            mitigations = try MitigationsFile.read(checkoutPath: checkoutPath)
        } catch {
            problems.append(ScanProblem(source: MitigationsFile.relativePath, message: "unreadable: \(error.localizedDescription)"))
        }
        return InventoryScan(items: result.items, sources: sources, problems: problems, mitigations: mitigations)
    }

    public func mainHead(projectID: UUID, repo: String, pinned: String?, fetch: Bool) async -> MainBranchHead {
        await MainBranch.resolve(projectID: projectID, repo: repo, pinned: pinned, fetch: fetch)
    }

    public func scan(projectID: UUID, checkoutPath: String, commit: String) async -> InventoryScan {
        let root = LockfileScanner.normalized(checkoutPath)
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: root)
        let read: (scan: LockfileScanResult, mitigations: [Mitigation], mitigationsProblem: String?)
        do {
            read = try await MainBranch.inventory(repo: root, commit: commit, scope: scope)
        } catch {
            return InventoryScan(items: [], sources: [], problems: [ScanProblem(source: "git", message: "\(error)")])
        }
        let result = await ProjectInventory.collect(projectID: projectID, checkoutPath: root, docker: docker, lockfiles: read.scan)
        var sources = result.files.map { ScannedSource(source: $0.path, kind: $0.kind.rawValue, count: $0.itemCount) }
        let listed = Set(sources.map(\.source))
        for extra in InventoryScan.sources(from: result.items) where !listed.contains(extra.source) { sources.append(extra) }
        var problems = result.problems.map { ScanProblem(source: $0.source, message: $0.message) }
        if let p = read.mitigationsProblem { problems.append(ScanProblem(source: MitigationsFile.relativePath, message: p)) }
        return InventoryScan(items: result.items, sources: sources, problems: problems, mitigations: read.mitigations)
    }

    public func checkoutChanges(checkout: String, mainCommit: String) async throws -> CheckoutChanges {
        let runner = MainBranch.gitRunner()
        guard let base = await MainBranch.mergeBase(checkout: checkout, commit: mainCommit, runner: runner) else {
            throw LockfileParseError("no common history with the main branch")
        }
        let set = try await DependencyChanges.workingTree(checkout: checkout, base: base, runner: runner)
        return CheckoutChanges(set: set, branch: await MainBranch.currentBranch(checkout: checkout, runner: runner))
    }

    public func scanThisMac() async -> InventoryScan {
        // Sources are the Nix profile(s), `homebrew` and `docker image …`,
        // each one ecosystem, so the kind is the rows' ecosystem.
        let result = await thisMac.collect()
        return InventoryScan(items: result.items, problems: result.problems.map { ScanProblem(source: $0.source, message: $0.message) })
    }

    public func watch(checkouts: [String], onChange: @escaping @Sendable (String) -> Void) {
        lock.lock(); defer { lock.unlock() }
        if watcher == nil { watcher = InventoryWatcher(handler: onChange) }
        watcher?.watch(roots: checkouts)
    }

    public func stopWatching() {
        lock.lock(); defer { lock.unlock() }
        watcher?.watch(roots: [])
        watcher = nil
    }
}
