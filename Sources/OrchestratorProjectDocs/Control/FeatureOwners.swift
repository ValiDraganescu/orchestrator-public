import Foundation

/// Which agent session owns each feature of a project:
/// `<App Support>/project-docs/<project id>-owners.json`, `{ "<feature>": "<session id>" }`.
///
/// `docs_feature_claim` sets it; the operator's comments on the feature go to
/// that session (`CommentDelivery`). An owner whose session is gone is cleared
/// by whoever notices. The file is small, so every call reads or writes it whole.
public struct FeatureOwners: Sendable {
    /// Posted (on the thread that wrote) whenever a project's owners change:
    /// a claim, a clear, a prune that dropped a closed session. `object` is the
    /// project's `UUID`. `ProjectDocsStore` republishes it, so the Features
    /// list shows a new owner at once.
    public static let didChange = Notification.Name("OrchestratorProjectDocs.FeatureOwners.didChange")

    private static let lock = NSLock()

    /// Nil: `DocsSettings.defaultDirectory()`.
    public let directory: URL?

    public init(directory: URL? = nil) {
        self.directory = directory
    }

    public func url(project: UUID) -> URL {
        (directory ?? DocsSettings.defaultDirectory()).appendingPathComponent("\(project.uuidString)-owners.json")
    }

    /// Every owned feature of the project.
    public func all(project: UUID) -> [String: UUID] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return read(project)
    }

    public func owner(feature: String, project: UUID) -> UUID? {
        all(project: project)[feature]
    }

    /// Makes `session` the feature's owner. Returns the owner it replaces, if another.
    @discardableResult
    public func set(feature: String, session: UUID, project: UUID) -> UUID? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var owners = read(project)
        let previous = owners[feature]
        guard previous != session else { return nil }
        owners[feature] = session
        write(owners, project)
        return previous == session ? nil : previous
    }

    public func clear(feature: String, project: UUID) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var owners = read(project)
        guard owners.removeValue(forKey: feature) != nil else { return }
        write(owners, project)
    }

    /// Clears every feature owned by a session that `isAlive` says is gone.
    /// Returns what is left.
    @discardableResult
    public func prune(project: UUID, isAlive: (UUID) -> Bool) -> [String: UUID] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let owners = read(project)
        let kept = owners.filter { isAlive($0.value) }
        if kept.count != owners.count { write(kept, project) }
        return kept
    }

    // Call with the lock held.
    private func read(_ project: UUID) -> [String: UUID] {
        guard let data = try? Data(contentsOf: url(project: project)),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var out: [String: UUID] = [:]
        for (feature, id) in raw {
            if let session = UUID(uuidString: id) { out[feature] = session }
        }
        return out
    }

    private func write(_ owners: [String: UUID], _ project: UUID) {
        let file = url(project: project)
        if owners.isEmpty {
            try? FileManager.default.removeItem(at: file)
            NotificationCenter.default.post(name: FeatureOwners.didChange, object: project)
            return
        }
        var raw: [String: String] = [:]
        for (feature, session) in owners { raw[feature] = session.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(raw) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        NotificationCenter.default.post(name: FeatureOwners.didChange, object: project)
    }
}
