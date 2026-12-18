import Foundation

/// The Project tree of every open project: whether its profile names a `tree` module (what
/// decides if the ribbon shows the Project tree) and the last tree read. One per app, an
/// `@EnvironmentObject` beside `ProjectDocsStore`.
///
/// Nothing here reads a file or starts a process on the main actor: `noteProfile` and `load`
/// do their work in detached tasks and publish when they are back. Views call them from `.task`.
@MainActor
public final class ProjectTreeStore: ObservableObject {
    public enum Content: Equatable, Sendable {
        /// The profile names no `tree` module.
        case noModule
        case tree(ProjectTree)
        case failed(ProjectTreeError)
    }

    /// The module each project's profile names, relative to its main checkout. No entry: none
    /// named (or the profile was not read yet).
    @Published public private(set) var modules: [UUID: String] = [:]
    /// What the last read gave; no entry until the first one is back.
    @Published public private(set) var contents: [UUID: Content] = [:]
    /// The projects whose tree is being read.
    @Published public private(set) var loading: Set<UUID> = []
    /// When each project's tree was last read.
    @Published public private(set) var loadedAt: [UUID: Date] = [:]

    private struct Stamp: Equatable {
        let revision: Int
        let docs: URL
        let module: String?
        let modified: Date?
    }

    private let loader: ProjectTreeLoader
    private var stamps: [UUID: Stamp] = [:]
    /// A read asked for while one was under way: run once more when it ends.
    private var again: [UUID: (project: DocsProject, docs: URL, revision: Int, force: Bool)] = [:]

    public init(loader: ProjectTreeLoader = ProjectTreeLoader()) {
        self.loader = loader
    }

    /// Whether the project's profile names a `tree` module, as last read. Safe in `body`.
    public func hasModule(_ projectID: UUID) -> Bool { modules[projectID] != nil }

    /// Re-reads the profile's `tree` key, off main. Call from `.task` when the docs become
    /// ready and whenever their revision changes.
    public func noteProfile(projectID: UUID, docs: URL) async {
        let module = await Task.detached(priority: .utility) { DocsProfile.load(docs: docs).tree }.value
        if modules[projectID] != module { modules[projectID] = module }
    }

    /// A closed project, or one whose docs are no longer ready.
    public func forget(_ projectID: UUID) {
        if modules[projectID] != nil { modules[projectID] = nil }
        contents[projectID] = nil
        loadedAt[projectID] = nil
        stamps[projectID] = nil
        again[projectID] = nil
    }

    /// Reads the project's tree unless the last read still stands: the same docs revision and
    /// the same module file (name and modification date). `force` reads anyway (Reload: the
    /// pages come from the project's code, which nothing here watches).
    public func load(_ project: DocsProject, docs: URL, revision: Int, force: Bool = false) async {
        let id = project.id
        if loading.contains(id) {
            again[id] = (project, docs, revision, force || (again[id]?.force ?? false))
            return
        }
        loading.insert(id)
        let mainCheckout = project.mainCheckout
        let (module, modified) = await Task.detached(priority: .userInitiated) { () -> (String?, Date?) in
            let profile = DocsProfile.load(docs: docs)
            let file = profile.treeURL(mainCheckout: mainCheckout)
            let date = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
            return (profile.tree, date)
        }.value
        if modules[id] != module { modules[id] = module }
        let stamp = Stamp(revision: revision, docs: docs, module: module, modified: modified)
        if force || stamps[id] != stamp || contents[id] == nil {
            let loader = self.loader
            let content: Content = await Task.detached(priority: .userInitiated) {
                do {
                    guard let tree = try await loader.load(mainCheckout: mainCheckout, docs: docs) else { return .noModule }
                    return .tree(tree)
                } catch let error as ProjectTreeError {
                    return .failed(error)
                } catch {
                    return .failed(.launchFailed(error.localizedDescription))
                }
            }.value
            stamps[id] = stamp
            if contents[id] != content { contents[id] = content }
            loadedAt[id] = Date()
        }
        loading.remove(id)
        if let next = again.removeValue(forKey: id) {
            await load(next.project, docs: next.docs, revision: next.revision, force: next.force)
        }
    }
}
